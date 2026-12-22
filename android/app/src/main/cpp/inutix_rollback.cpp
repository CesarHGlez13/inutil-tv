#include "inutix_rollback.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>
#include <zlib.h>

#include <algorithm>
#include <chrono>
#include <cstring>

namespace inutix {

static constexpr uint16_t kPacketMagic = 0x4958;
static constexpr uint8_t  kTypeInput   = 1;
static constexpr uint8_t  kTypePing    = 2;
static constexpr uint8_t  kTypePong    = 3;

// Umbrales anti-congelamiento para redes móviles 4G/5G y handoff Wi-Fi <-> Datos:
// - Tras 220 ms sin respuesta del rival, se predice neutro (0) para evitar botones pegados.
// - Tras 650 ms sin paquetes del rival, se libera el lock de frames (NUNCA se congela el anfitrión).
// - Máximo 18 micro-esperas consecutivas (~108 ms) incluso si el rival tiene picos de jitter.
static constexpr uint32_t kPeerNeutralMs = 220;
static constexpr uint32_t kPeerStallMs   = 650;
static constexpr int32_t  kMaxConsecutiveLockTicks = 18;

RollbackEngine::RollbackEngine() = default;

RollbackEngine::~RollbackEngine() {
    closeUdpSocket();
}

uint32_t RollbackEngine::nowMs() {
    using namespace std::chrono;
    return static_cast<uint32_t>(
        duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count());
}

uint32_t RollbackEngine::crc32(const uint8_t* data, size_t len) {
    if (!data || len == 0) return 0;
    return static_cast<uint32_t>(::crc32(0L, data, static_cast<uInt>(len)));
}

bool RollbackEngine::compressState(const uint8_t* src, size_t srcLen, std::vector<uint8_t>& out) {
    if (!src || srcLen == 0) return false;
    // Prefijo de 4 bytes con el tamaño sin comprimir (little-endian) + flujo zlib nivel 1 (ultra rápido)
    uLongf bound = ::compressBound(static_cast<uLong>(srcLen));
    out.resize(4 + bound);
    uint32_t rawSize = static_cast<uint32_t>(srcLen);
    std::memcpy(out.data(), &rawSize, 4);
    uLongf destLen = bound;
    int rc = ::compress2(out.data() + 4, &destLen, src, static_cast<uLong>(srcLen), 1);
    if (rc != Z_OK) {
        out.clear();
        return false;
    }
    out.resize(4 + destLen);
    return true;
}

bool RollbackEngine::decompressState(const uint8_t* src, size_t srcLen, std::vector<uint8_t>& out) {
    if (!src || srcLen <= 4) return false;
    uint32_t rawSize = 0;
    std::memcpy(&rawSize, src, 4);
    if (rawSize == 0 || rawSize > 16u * 1024u * 1024u) return false;
    out.resize(rawSize);
    uLongf destLen = rawSize;
    int rc = ::uncompress(out.data(), &destLen, src + 4, static_cast<uLong>(srcLen - 4));
    if (rc != Z_OK) {
        out.clear();
        return false;
    }
    out.resize(destLen);
    return true;
}

void RollbackEngine::start(int localSlot,
                           int playerCount,
                           int inputDelay,
                           int maxRollback,
                           int32_t initialFrame) {
    std::lock_guard<std::mutex> lk(mu_);
    active_ = true;
    localSlot_ = std::clamp(localSlot, 0, kMaxPlayers - 1);
    playerCount_ = std::clamp(playerCount, 2, kMaxPlayers);
    autoDelay_ = (inputDelay < 0);
    inputDelay_ = autoDelay_ ? 2 : std::clamp(inputDelay, 0, 6);
    maxRollback_ = std::clamp(maxRollback, 2, kStateRingSize - 2);
    currentFrame_ = std::max<int32_t>(0, initialFrame);
    simFrame_ = currentFrame_;
    confirmedFrame_ = currentFrame_ - 1;
    rollbackCount_ = 0;
    maxRollbackDepth_ = 0;
    desyncCount_ = 0;
    lockTicks_ = 0;
    pingMs_ = 0;
    jitterMs_ = 0;
    needsResync_ = false;
    peerStalled_ = false;
    remoteChecksumFrame_ = -1;
    remoteChecksum_ = 0;
    lastLocalChecksumFrame_ = -1;
    lastLocalChecksum_ = 0;
    uint32_t now = nowMs();
    lastPingSentMs_ = 0;
    lastAutoDelayMs_ = now;
    lastResyncReqMs_ = 0;
    sessionStartMs_ = now;

    for (int p = 0; p < kMaxPlayers; ++p) {
        remoteNewestFrame_[p] = currentFrame_ - 1;
        lastConfirmedMask_[p] = 0;
        lastRemoteRecvMs_[p] = now;
        lastRemoteTs_[p] = 0;
        slotStalled_[p] = false;
    }
    for (int i = 0; i < kInputHistorySize; ++i) {
        history_[i] = FrameInputs{};
    }
    for (int i = 0; i < kStateRingSize; ++i) {
        stateRing_[i].frame = -1;
        stateRing_[i].crc = 0;
    }

    // Sembrar los primeros `inputDelay_` frames locales con 0 para arranque limpio
    for (int d = 0; d < inputDelay_; ++d) {
        int32_t f = currentFrame_ + d;
        auto& h = history_[f % kInputHistorySize];
        h.frame = f;
        h.masks[localSlot_] = 0;
        h.confirmed[localSlot_] = true;
    }
}

void RollbackEngine::stop() {
    std::lock_guard<std::mutex> lk(mu_);
    active_ = false;
    udpDirect_ = false;
    peerStalled_ = false;
    lockTicks_ = 0;
    closeUdpSocket();
}

void RollbackEngine::setInputDelay(int frames) {
    std::lock_guard<std::mutex> lk(mu_);
    if (frames < 0) {
        autoDelay_ = true;
    } else {
        autoDelay_ = false;
        inputDelay_ = std::clamp(frames, 0, 6);
    }
}

void RollbackEngine::notifyPeerSilent(int slot) {
    std::lock_guard<std::mutex> lk(mu_);
    if (!active_ || slot < 0 || slot >= kMaxPlayers || slot == localSlot_) return;
    slotStalled_[slot] = true;
    lastConfirmedMask_[slot] = 0;
    peerStalled_ = true;
    lockTicks_ = 0;
}

void RollbackEngine::requestResync() {
    std::lock_guard<std::mutex> lk(mu_);
    if (!active_) return;
    needsResync_ = true;
    lockTicks_ = 0;
}

bool RollbackEngine::isActive() const {
    std::lock_guard<std::mutex> lk(mu_);
    return active_;
}

bool RollbackEngine::bindUdpSocket(int localPort, const std::string& peerHost, int peerPort) {
    closeUdpSocket();
    int fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return false;

    int reuse = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
    int flags = ::fcntl(fd, F_GETFL, 0);
    ::fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons(static_cast<uint16_t>(std::max(0, localPort)));
    if (::bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        ::close(fd);
        return false;
    }

    socklen_t len = sizeof(addr);
    if (::getsockname(fd, reinterpret_cast<sockaddr*>(&addr), &len) == 0) {
        udpBoundPort_ = ntohs(addr.sin_port);
    }
    udpFd_ = fd;
    peerHost_ = peerHost;
    peerPort_ = peerPort;
    udpDirect_ = false;
    lastUdpRecvMs_ = 0;
    return true;
}

void RollbackEngine::closeUdpSocket() {
    if (udpFd_ >= 0) {
        ::close(udpFd_);
        udpFd_ = -1;
    }
    udpBoundPort_ = 0;
    udpDirect_ = false;
}

void RollbackEngine::pollUdp() {
    if (udpFd_ < 0) return;
    uint8_t buf[128];
    sockaddr_in from{};
    socklen_t fromLen = sizeof(from);
    for (int i = 0; i < 32; ++i) {
        ssize_t n = ::recvfrom(udpFd_, buf, sizeof(buf), 0,
                               reinterpret_cast<sockaddr*>(&from), &fromLen);
        if (n <= 0) break;
        if (static_cast<size_t>(n) == sizeof(RollbackPacket) ||
            static_cast<size_t>(n) == sizeof(RollbackPacketV1)) {
            {
                std::lock_guard<std::mutex> lk(mu_);
                udpDirect_ = true;
                lastUdpRecvMs_ = nowMs();
            }
            ingestRemotePacket(buf, static_cast<size_t>(n));
        }
    }
}

void RollbackEngine::ingestRemotePacket(const uint8_t* data, size_t len) {
    if (!data || len < sizeof(RollbackPacketV1)) return;
    RollbackPacket pkt{};
    bool hasEcho = false;
    if (len >= sizeof(RollbackPacket)) {
        std::memcpy(&pkt, data, sizeof(RollbackPacket));
        hasEcho = true;
    } else {
        RollbackPacketV1 v1{};
        std::memcpy(&v1, data, sizeof(RollbackPacketV1));
        pkt.magic = v1.magic;
        pkt.type = v1.type;
        pkt.slot = v1.slot;
        pkt.frame = v1.frame;
        pkt.ackFrame = v1.ackFrame;
        pkt.checksum = v1.checksum;
        pkt.inputCount = v1.inputCount;
        pkt.flags = v1.flags;
        for (int i = 0; i < kLegacyPacketRedundancy; ++i) {
            pkt.inputs[i] = v1.inputs[i];
        }
        pkt.timestampMs = v1.timestampMs;
        pkt.echoTimestampMs = 0;
    }
    if (pkt.magic != kPacketMagic) return;

    std::lock_guard<std::mutex> lk(mu_);
    if (!active_) return;

    const uint32_t now = nowMs();

    if (pkt.type == kTypePong) {
        if (now >= pkt.timestampMs) {
            int32_t rtt = static_cast<int32_t>(now - pkt.timestampMs);
            if (rtt >= 0 && rtt < 2500) {
                int32_t delta = (pingMs_ == 0) ? 0 : std::abs(rtt - pingMs_);
                jitterMs_ = (jitterMs_ * 3 + delta) / 4;
                pingMs_ = (pingMs_ == 0) ? rtt : ((pingMs_ * 3 + rtt) / 4);
            }
        }
        return;
    }

    if (pkt.type == kTypePing) {
        // Responder pong rápido si tenemos UDP directo
        if (udpFd_ >= 0 && !peerHost_.empty() && peerPort_ > 0) {
            RollbackPacket pong = pkt;
            pong.type = kTypePong;
            pong.slot = static_cast<uint8_t>(localSlot_);
            sockaddr_in dst{};
            dst.sin_family = AF_INET;
            dst.sin_port = htons(static_cast<uint16_t>(peerPort_));
            if (::inet_pton(AF_INET, peerHost_.c_str(), &dst.sin_addr) == 1) {
                ::sendto(udpFd_, &pong, sizeof(pong), 0,
                         reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
            }
        }
        return;
    }

    if (pkt.type != kTypeInput) return;
    int slot = static_cast<int>(pkt.slot);
    if (slot < 0 || slot >= playerCount_ || slot == localSlot_) return;

    const bool wasStalled = slotStalled_[slot];
    slotStalled_[slot] = false;
    bool anyStillStalled = false;
    for (int p = 0; p < playerCount_; ++p) {
        if (p != localSlot_ && slotStalled_[p]) {
            anyStillStalled = true;
            break;
        }
    }
    peerStalled_ = anyStillStalled;
    lastRemoteRecvMs_[slot] = now;
    if (pkt.timestampMs != 0) {
        lastRemoteTs_[slot] = pkt.timestampMs;
    }

    // Medir RTT + Jitter reales usando eco de nuestro propio reloj steady_clock
    // (funciona tanto en UDP directo como a través de WSS Relay en datos móviles 4G/5G).
    if (hasEcho && pkt.echoTimestampMs != 0 && now >= pkt.echoTimestampMs) {
        int32_t rtt = static_cast<int32_t>(now - pkt.echoTimestampMs);
        if (rtt >= 0 && rtt < 2500) {
            int32_t delta = (pingMs_ == 0) ? 0 : std::abs(rtt - pingMs_);
            jitterMs_ = (jitterMs_ * 3 + delta) / 4;
            pingMs_ = (pingMs_ == 0) ? rtt : ((pingMs_ * 3 + rtt) / 4);
        }
    }

    // Si el rival solicita resync explícito, o regresó tras una desconexión/segundo plano
    // con brecha superior a la ventana de rollback, disparar resync automático inmediato.
    const int32_t frameGap = std::abs(pkt.frame - currentFrame_);
    if (((pkt.flags & 1) != 0 || wasStalled || frameGap > (maxRollback_ + 4)) &&
        (now - lastResyncReqMs_ > 1500)) {
        needsResync_ = true;
        lastResyncReqMs_ = now;
    }

    const int maxCount = hasEcho ? kPacketRedundancy : kLegacyPacketRedundancy;
    int count = std::clamp<int>(pkt.inputCount, 1, maxCount);
    for (int i = 0; i < count; ++i) {
        int32_t f = pkt.frame - i;
        if (f < 0 || f < currentFrame_ - kInputHistorySize + 4) continue;
        auto& h = history_[f % kInputHistorySize];
        if (h.frame != f) {
            h = FrameInputs{};
            h.frame = f;
        }
        h.masks[slot] = pkt.inputs[i];
        h.confirmed[slot] = true;
        if (f > remoteNewestFrame_[slot]) {
            remoteNewestFrame_[slot] = f;
            lastConfirmedMask_[slot] = pkt.inputs[i];
        }
    }

    // Verificación CRC32 anti-desync solo sobre frames 100% confirmados (múltiplos de 60)
    if (pkt.checksum != 0 && pkt.ackFrame >= 60) {
        int32_t chkFrame = pkt.ackFrame - (pkt.ackFrame % 60);
        remoteChecksumFrame_ = chkFrame;
        remoteChecksum_ = pkt.checksum;
        if (lastLocalChecksumFrame_ == chkFrame &&
            lastLocalChecksum_ != 0 &&
            lastLocalChecksum_ != remoteChecksum_) {
            desyncCount_++;
            needsResync_ = true;
        }
    }
}

void RollbackEngine::resetTimelineToFrame(int32_t frame,
                                          const uint8_t* stateData,
                                          size_t stateSize) {
    std::lock_guard<std::mutex> lk(mu_);
    currentFrame_ = std::max<int32_t>(0, frame);
    simFrame_ = currentFrame_;
    confirmedFrame_ = currentFrame_ - 1;
    needsResync_ = false;
    peerStalled_ = false;
    lockTicks_ = 0;
    const uint32_t now = nowMs();
    for (int p = 0; p < kMaxPlayers; ++p) {
        remoteNewestFrame_[p] = currentFrame_ - 1;
        lastConfirmedMask_[p] = 0;
        lastRemoteRecvMs_[p] = now;
        slotStalled_[p] = false;
    }
    for (int i = 0; i < kInputHistorySize; ++i) {
        history_[i] = FrameInputs{};
    }
    for (int i = 0; i < kStateRingSize; ++i) {
        stateRing_[i].frame = -1;
    }
    for (int d = 0; d < inputDelay_; ++d) {
        int32_t f = currentFrame_ + d;
        auto& h = history_[f % kInputHistorySize];
        h.frame = f;
        h.masks[localSlot_] = 0;
        h.confirmed[localSlot_] = true;
    }
    if (stateData && stateSize > 0) {
        auto& slot = stateRing_[currentFrame_ % kStateRingSize];
        slot.frame = currentFrame_;
        slot.data.assign(stateData, stateData + stateSize);
        slot.crc = crc32(stateData, stateSize);
    }
}

void RollbackEngine::recordLocalInput(int32_t targetFrame, uint16_t mask) {
    auto& h = history_[targetFrame % kInputHistorySize];
    if (h.frame != targetFrame) {
        h = FrameInputs{};
        h.frame = targetFrame;
    }
    h.masks[localSlot_] = mask;
    h.predicted[localSlot_] = mask;
    h.confirmed[localSlot_] = true;
    lastConfirmedMask_[localSlot_] = mask;
    if (targetFrame > remoteNewestFrame_[localSlot_]) {
        remoteNewestFrame_[localSlot_] = targetFrame;
    }
}

uint16_t RollbackEngine::getInputFor(int32_t frame, int port) const {
    if (frame < 0 || port < 0 || port >= kMaxPlayers) return 0;
    const auto& h = history_[frame % kInputHistorySize];
    if (h.frame == frame && h.confirmed[port]) {
        return h.masks[port];
    }
    return lastConfirmedMask_[port];
}

void RollbackEngine::saveRingState(int32_t frame, const SaveStateFn& saveFn) {
    auto& slot = stateRing_[frame % kStateRingSize];
    if (saveFn(slot.data)) {
        slot.frame = frame;
        slot.crc = 0;
    }
}

int32_t RollbackEngine::findEarliestMispredictionLocked() const {
    int32_t earliest = -1;
    int32_t start = std::max<int32_t>(confirmedFrame_ + 1, currentFrame_ - maxRollback_);
    if (start < 0) start = 0;

    for (int32_t f = start; f < currentFrame_; ++f) {
        const auto& h = history_[f % kInputHistorySize];
        if (h.frame != f) continue;
        for (int p = 0; p < playerCount_; ++p) {
            if (p == localSlot_) continue;
            if (h.confirmed[p] && h.masks[p] != h.predicted[p]) {
                earliest = f;
                return earliest;
            }
        }
    }
    return -1;
}

void RollbackEngine::sendInputPacketLocked(int32_t newestFrame,
                                           const SendPacketFn& relaySendFn) {
    RollbackPacket pkt{};
    pkt.magic = kPacketMagic;
    pkt.type = kTypeInput;
    pkt.slot = static_cast<uint8_t>(localSlot_);
    pkt.frame = newestFrame;

    int32_t minRemote = currentFrame_;
    uint32_t echoTs = 0;
    uint32_t newestPeerRx = 0;
    for (int p = 0; p < playerCount_; ++p) {
        if (p == localSlot_) continue;
        if (!slotStalled_[p]) {
            minRemote = std::min(minRemote, remoteNewestFrame_[p]);
        }
        if (lastRemoteTs_[p] != 0 && lastRemoteRecvMs_[p] >= newestPeerRx) {
            newestPeerRx = lastRemoteRecvMs_[p];
            echoTs = lastRemoteTs_[p];
        }
    }
    pkt.ackFrame = (lastLocalChecksumFrame_ >= 60) ? lastLocalChecksumFrame_ : minRemote;
    pkt.checksum = lastLocalChecksum_;
    pkt.flags = needsResync_ ? 1 : 0;
    pkt.timestampMs = nowMs();
    pkt.echoTimestampMs = echoTs;

    uint8_t count = 0;
    for (int i = 0; i < kPacketRedundancy; ++i) {
        int32_t f = newestFrame - i;
        if (f < 0) break;
        const auto& h = history_[f % kInputHistorySize];
        pkt.inputs[i] = (h.frame == f) ? h.masks[localSlot_] : 0;
        count++;
    }
    pkt.inputCount = std::max<uint8_t>(1, count);

    bool sentUdp = false;
    if (udpFd_ >= 0 && !peerHost_.empty() && peerPort_ > 0) {
        sockaddr_in dst{};
        dst.sin_family = AF_INET;
        dst.sin_port = htons(static_cast<uint16_t>(peerPort_));
        if (::inet_pton(AF_INET, peerHost_.c_str(), &dst.sin_addr) == 1) {
            ssize_t w = ::sendto(udpFd_, &pkt, sizeof(pkt), 0,
                                 reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
            sentUdp = (w == static_cast<ssize_t>(sizeof(pkt)));
        }
    }

    // Si UDP directo está confirmado activo (<2s), ahorramos el hop de WSS;
    // de lo contrario enviamos por WSS Relay (~2.2 KB/s) para funcionar tras CGNAT 4G.
    uint32_t now = nowMs();
    if (udpDirect_ && (now - lastUdpRecvMs_ > 2500)) {
        udpDirect_ = false;
    }
    if (!sentUdp || !udpDirect_) {
        if (relaySendFn) {
            relaySendFn(reinterpret_cast<const uint8_t*>(&pkt), sizeof(pkt));
        }
    }
}

int RollbackEngine::stepSimulation(uint16_t localMask,
                                   const SaveStateFn& saveFn,
                                   const LoadStateFn& loadFn,
                                   const StepFrameFn& stepFn,
                                   const SendPacketFn& relaySendFn) {
    pollUdp();

    int32_t rollbackFrom = -1;
    int32_t targetFrame = 0;
    int pacingDelayMs = 0;

    {
        std::lock_guard<std::mutex> lk(mu_);
        if (!active_) {
            simFrame_ = currentFrame_;
            return 0;
        }

        // 1. Auto-ajuste suave de inputDelay en datos móviles (cada 1.5 s) para fluidez sin teleport
        const uint32_t now = nowMs();
        if (autoDelay_ && pingMs_ > 0 && (now - lastAutoDelayMs_ >= 1500)) {
            lastAutoDelayMs_ = now;
            int32_t oneWayBudget = (pingMs_ / 2) + jitterMs_;
            int targetDelay = 1;
            if (oneWayBudget > 148) targetDelay = 5;
            else if (oneWayBudget > 102) targetDelay = 4;
            else if (oneWayBudget > 62) targetDelay = 3;
            else if (oneWayBudget > 28) targetDelay = 2;
            if (targetDelay > inputDelay_) {
                inputDelay_ = std::min(5, inputDelay_ + 1);
            } else if (targetDelay < inputDelay_) {
                inputDelay_ = std::max(1, inputDelay_ - 1);
            }
        }

        // 2. Registrar entrada local en (currentFrame_ + inputDelay_) y enviarla al rival
        int32_t inputFrame = currentFrame_ + inputDelay_;
        recordLocalInput(inputFrame, localMask);
        sendInputPacketLocked(inputFrame, relaySendFn);

        // 3. Evaluar salud de rivales: NUNCA congelar si un rival cambia Wi-Fi <-> Datos o sale de la app
        int32_t minRemote = currentFrame_;
        bool anyActiveRemote = false;
        bool anyStalled = false;
        for (int p = 0; p < playerCount_; ++p) {
            if (p == localSlot_) continue;
            uint32_t silentMs = now - lastRemoteRecvMs_[p];
            if (silentMs > kPeerNeutralMs) {
                // Evita que un personaje siga corriendo hacia el abismo si el rival pierde red
                lastConfirmedMask_[p] = 0;
            }
            if (silentMs > kPeerStallMs) {
                slotStalled_[p] = true;
                anyStalled = true;
                continue;
            }
            if (remoteNewestFrame_[p] >= 0) {
                minRemote = std::min(minRemote, remoteNewestFrame_[p]);
                anyActiveRemote = true;
            }
        }
        peerStalled_ = anyStalled;

        // 4. Comprobar si algún frame pasado tuvo misprediction respecto a lo predicho
        rollbackFrom = findEarliestMispredictionLocked();
        targetFrame = currentFrame_;

        // 5. Control de ventaja de frames (GGPO pacing) CON protección anti-congelamiento
        if (anyActiveRemote) {
            int32_t advantage = currentFrame_ - minRemote;
            if (advantage > maxRollback_) {
                if (lockTicks_ < kMaxConsecutiveLockTicks) {
                    lockTicks_++;
                    return 6;
                }
                // Límite de micro-espera superado (~108 ms): seguimos avanzando fluidamente
                // en lugar de congelar ambos dispositivos; al volver el rival habrá resync.
                lockTicks_ = 0;
                pacingDelayMs = 3;
            } else {
                lockTicks_ = 0;
                if (advantage >= 2) {
                    pacingDelayMs = std::min(3, advantage - 1);
                }
            }
        } else {
            lockTicks_ = 0;
        }
    }

    // 4. EJECUTAR ROLLBACK REAL (si hubo misprediction)
    if (rollbackFrom >= 0 && rollbackFrom < targetFrame) {
        const auto& saved = stateRing_[rollbackFrom % kStateRingSize];
        if (saved.frame == rollbackFrom && !saved.data.empty() && loadFn(saved.data.data(), saved.data.size())) {
            int32_t depth = targetFrame - rollbackFrom;
            {
                std::lock_guard<std::mutex> lk(mu_);
                rollbackCount_++;
                if (depth > maxRollbackDepth_) maxRollbackDepth_ = depth;
            }
            // Re-simular silenciosamente desde rollbackFrom hasta targetFrame - 1
            for (int32_t f = rollbackFrom; f < targetFrame; ++f) {
                {
                    std::lock_guard<std::mutex> lk(mu_);
                    simFrame_ = f;
                    auto& h = history_[f % kInputHistorySize];
                    if (h.frame == f) {
                        for (int p = 0; p < playerCount_; ++p) {
                            h.predicted[p] = getInputFor(f, p);
                        }
                    }
                }
                saveRingState(f, saveFn);
                stepFn(/*isRollback=*/true);
            }
        }
    }

    // 5. Avanzar confirmedFrame_ hasta el último frame con todos los jugadores confirmados
    {
        std::lock_guard<std::mutex> lk(mu_);
        while (confirmedFrame_ + 1 < currentFrame_) {
            int32_t next = confirmedFrame_ + 1;
            const auto& h = history_[next % kInputHistorySize];
            if (h.frame != next) break;
            bool allOk = true;
            for (int p = 0; p < playerCount_; ++p) {
                if (!h.confirmed[p]) {
                    allOk = false;
                    break;
                }
            }
            if (!allOk) break;
            confirmedFrame_ = next;
            if (confirmedFrame_ > 0 && (confirmedFrame_ % 60) == 0) {
                auto& s = stateRing_[confirmedFrame_ % kStateRingSize];
                if (s.frame == confirmedFrame_ && !s.data.empty()) {
                    s.crc = crc32(s.data.data(), s.data.size());
                    lastLocalChecksumFrame_ = confirmedFrame_;
                    lastLocalChecksum_ = s.crc;
                    if (remoteChecksumFrame_ == confirmedFrame_ &&
                        remoteChecksum_ != 0 &&
                        remoteChecksum_ != s.crc) {
                        desyncCount_++;
                        needsResync_ = true;
                    }
                }
            }
        }

        // Guardar predicciones usadas para currentFrame_ antes de ejecutar retro_run()
        simFrame_ = currentFrame_;
        auto& h = history_[currentFrame_ % kInputHistorySize];
        if (h.frame != currentFrame_) {
            h = FrameInputs{};
            h.frame = currentFrame_;
        }
        for (int p = 0; p < playerCount_; ++p) {
            h.predicted[p] = getInputFor(currentFrame_, p);
        }
    }

    // 6. Guardar snapshot del frame actual en el ring-buffer y ejecutar 1 frame visible
    saveRingState(currentFrame_, saveFn);
    stepFn(/*isRollback=*/false);

    {
        std::lock_guard<std::mutex> lk(mu_);
        currentFrame_++;
    }

    return pacingDelayMs;
}

uint16_t RollbackEngine::activeInputForPort(int port) const {
    if (port < 0 || port >= kMaxPlayers) return 0;
    std::lock_guard<std::mutex> lk(mu_);
    return getInputFor(simFrame_, port);
}

RollbackStats RollbackEngine::getStats() const {
    std::lock_guard<std::mutex> lk(mu_);
    RollbackStats s;
    s.currentFrame = currentFrame_;
    s.confirmedFrame = confirmedFrame_;
    int32_t minRemote = currentFrame_;
    for (int p = 0; p < playerCount_; ++p) {
        if (p == localSlot_) continue;
        if (remoteNewestFrame_[p] >= 0) {
            minRemote = std::min(minRemote, remoteNewestFrame_[p]);
        }
    }
    s.frameAdvantage = currentFrame_ - minRemote;
    s.pingMs = pingMs_;
    s.jitterMs = jitterMs_;
    s.rollbackCount = rollbackCount_;
    s.maxRollbackDepth = maxRollbackDepth_;
    s.desyncCount = desyncCount_;
    s.inputDelay = inputDelay_;
    s.active = active_;
    s.udpDirect = udpDirect_;
    s.needsResync = needsResync_;
    s.peerStalled = peerStalled_;
    return s;
}

} // namespace inutix
