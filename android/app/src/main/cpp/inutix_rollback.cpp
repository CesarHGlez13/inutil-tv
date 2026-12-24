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
#ifdef __ANDROID__
#include <android/log.h>
#define RB_LOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixRollback", __VA_ARGS__)
#else
#define RB_LOGI(...) ((void)0)
#endif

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
    // Nivel 1 siempre: en estados de varios MB el nivel 6 tarda ~6x más por un ~5% extra
    // de compresión; la velocidad manda (el relay admite 3 MB y la redundancia UDP cubre pérdidas).
    const int level = 1;
    uLongf bound = ::compressBound(static_cast<uLong>(srcLen));
    out.resize(4 + bound);
    uint32_t rawSize = static_cast<uint32_t>(srcLen);
    std::memcpy(out.data(), &rawSize, 4);
    uLongf destLen = bound;
    int rc = ::compress2(out.data() + 4, &destLen, src, static_cast<uLong>(srcLen), level);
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
    playerCount_ = std::clamp(std::max(playerCount, localSlot_ + 1), 2, kMaxPlayers);
    if (playerCount_ > 2) {
        // P2P 1-a-1 solo aplica a 2J; en 3-4J se usa Direct UDP Relay (star) o WS broadcast.
        udpDirect_ = false;
    }
    autoDelay_ = (inputDelay < 0);
    maxRollback_ = std::clamp(maxRollback, 2, kStateRingSize - 2);
    // Núcleos 3D pesados (PS1/N64/PSP usan maxRollback<=12): retraso base de 3f para evitar
    // rollbacks constantes (que vacían el JIT dynarec y serializan 4-16 MB) y ring con margen.
    heavyCore_ = (maxRollback_ <= 12);
    ringCap_ = heavyCore_ ? std::min(kStateRingSize, maxRollback_ + 6) : kStateRingSize;
    inputDelay_ = autoDelay_ ? (heavyCore_ ? 3 : 2) : std::clamp(inputDelay, 0, 6);
    currentFrame_ = std::max<int32_t>(0, initialFrame);
    simFrame_ = currentFrame_;
    confirmedFrame_ = currentFrame_ - 1;
    rollbackCount_ = 0;
    maxRollbackDepth_ = 0;
    desyncCount_ = 0;
    lockTicks_ = 0;
    windowStallTicks_ = 0;
    pingMs_ = 0;
    jitterMs_ = 0;
    needsResync_ = false;
    peerStalled_ = false;
    syncHoldActive_ = false;
    syncHoldFrame_ = currentFrame_;
    syncHoldStartMs_ = 0;
    remoteChecksumFrame_ = -1;
    remoteChecksum_ = 0;
    lastLocalChecksumFrame_ = -1;
    lastLocalChecksum_ = 0;
    crcHead_ = 0;
    for (int i = 0; i < kCrcHistorySize; ++i) {
        crcHistory_[i] = CrcEntry{};
    }
    uint32_t now = nowMs();
    lastPingSentMs_ = 0;
    // Gracia inicial tras arrancar para evitar tormentas de resync mientras llega el snapshot inicial
    lastAutoDelayMs_ = now;
    lastDelayDecreaseMs_ = now;
    lastResyncReqMs_ = now;
    sessionStartMs_ = now;

    for (int p = 0; p < kMaxPlayers; ++p) {
        remoteNewestFrame_[p] = currentFrame_ - 1;
        lastConfirmedMask_[p] = 0;
        lastRemoteRecvMs_[p] = now;
        lastRemoteTs_[p] = 0;
        remoteReportedLag_[p] = 0;
        remoteHasLag_[p] = false;
        slotStalled_[p] = false;
        lastSlotUdpRecvMs_[p] = 0;
    }
    lastRelativeAdvantage_ = 0;
    lastSentLocalMask_ = 0;
    lastRelaySentFrame_ = -100;
    for (int i = 0; i < kInputHistorySize; ++i) {
        history_[i] = FrameInputs{};
    }
    for (int i = 0; i < kStateRingSize; ++i) {
        stateRing_[i].frame = -1;
        stateRing_[i].crc = 0;
        if (i >= ringCap_) {
            std::vector<uint8_t>().swap(stateRing_[i].data);
        }
    }

    // Sembrar los primeros `inputDelay_` frames locales con 0 para arranque limpio
    for (int d = 0; d < inputDelay_; ++d) {
        int32_t f = currentFrame_ + d;
        auto& h = history_[f % kInputHistorySize];
        h.frame = f;
        h.masks[localSlot_] = 0;
        h.predicted[localSlot_] = 0;
        h.confirmed[localSlot_] = true;
    }
    lastRecordedLocalFrame_ = currentFrame_ + inputDelay_ - 1;
    remoteNewestFrame_[localSlot_] = lastRecordedLocalFrame_;
}

void RollbackEngine::stop() {
    std::lock_guard<std::mutex> lk(mu_);
    active_ = false;
    udpDirect_ = false;
    peerStalled_ = false;
    syncHoldActive_ = false;
    lockTicks_ = 0;
    for (int i = 0; i < kStateRingSize; ++i) {
        stateRing_[i].frame = -1;
        stateRing_[i].crc = 0;
        std::vector<uint8_t>().swap(stateRing_[i].data);
    }
    closeUdpSocket();
}

void RollbackEngine::setPlayerCount(int playerCount) {
    std::lock_guard<std::mutex> lk(mu_);
    int next = std::clamp(std::max(playerCount, localSlot_ + 1), 2, kMaxPlayers);
    const uint32_t now = nowMs();
    if (next > playerCount_) {
        for (int p = playerCount_; p < next; ++p) {
            if (p == localSlot_) continue;
            remoteNewestFrame_[p] = currentFrame_ - 1;
            lastConfirmedMask_[p] = 0;
            lastRemoteRecvMs_[p] = now;
            lastRemoteTs_[p] = 0;
            remoteReportedLag_[p] = 0;
            remoteHasLag_[p] = false;
            slotStalled_[p] = false;
            lastSlotUdpRecvMs_[p] = 0;
        }
    }
    playerCount_ = next;
    if (playerCount_ > 2 && udpDirect_) {
        udpDirect_ = false;
        RB_LOGI("3-4J activo (playerCount=%d): desactivando P2P 1-a-1 a favor de UDP Relay/WS broadcast", playerCount_);
    }
}

int RollbackEngine::playerCount() const {
    std::lock_guard<std::mutex> lk(mu_);
    return playerCount_;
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

void RollbackEngine::clearNeedsResync() {
    std::lock_guard<std::mutex> lk(mu_);
    needsResync_ = false;
    lastResyncReqMs_ = nowMs();
}

void RollbackEngine::beginSyncHold(int32_t holdFrame, uint32_t maxHoldMs) {
    std::lock_guard<std::mutex> lk(mu_);
    if (!active_) return;
    syncHoldActive_ = true;
    syncHoldFrame_ = std::max<int32_t>(0, holdFrame);
    syncHoldStartMs_ = nowMs();
    syncHoldMaxMs_ = std::clamp<uint32_t>(maxHoldMs, 300u, 3500u);
    lastResyncReqMs_ = syncHoldStartMs_;
    RB_LOGI("SyncHold activado en frame=%d (max=%ums)", syncHoldFrame_, syncHoldMaxMs_);
}

bool RollbackEngine::isSyncHolding() const {
    std::lock_guard<std::mutex> lk(mu_);
    return syncHoldActive_;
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
    {
        std::lock_guard<std::mutex> lk(mu_);
        udpFd_ = fd;
        peerHost_ = peerHost;
        peerPort_ = peerPort;
        peerLocalHost_.clear();
        peerLocalPort_ = 0;
        learnedPeerHost_.clear();
        learnedPeerPort_ = 0;
        discoveredPubHost_.clear();
        discoveredPubPort_ = 0;
        udpDirect_ = false;
        lastUdpRecvMs_ = 0;
        lastStunProbeMs_ = 0;
        lastPunchMs_ = 0;
    }
    sendStunProbes();
    return true;
}

void RollbackEngine::setUdpPeers(const std::string& publicHost, int publicPort,
                                 const std::string& localHost, int localPort) {
    std::lock_guard<std::mutex> lk(mu_);
    if (!publicHost.empty() && publicPort > 0) {
        peerHost_ = publicHost;
        peerPort_ = publicPort;
    }
    if (!localHost.empty() && localPort > 0) {
        peerLocalHost_ = localHost;
        peerLocalPort_ = localPort;
    }
    lastPunchMs_ = 0; // disparar UDP hole-punching de inmediato
}

void RollbackEngine::setUdpRelay(const std::string& relayHost, int relayPort, uint32_t roomToken) {
    if (relayHost.empty() || relayPort <= 0 || roomToken == 0) {
        std::lock_guard<std::mutex> lk(mu_);
        udpRelayIp_.clear();
        udpRelayPort_ = 0;
        udpRelayToken_ = 0;
        udpRelayActive_ = false;
        return;
    }
    std::string resolvedIp;
    in_addr directAddr{};
    if (::inet_pton(AF_INET, relayHost.c_str(), &directAddr) == 1) {
        resolvedIp = relayHost;
    } else {
        addrinfo hints{};
        hints.ai_family = AF_INET;
        hints.ai_socktype = SOCK_DGRAM;
        addrinfo* res = nullptr;
        if (::getaddrinfo(relayHost.c_str(), nullptr, &hints, &res) == 0 && res) {
            auto* sin = reinterpret_cast<sockaddr_in*>(res->ai_addr);
            char ipBuf[INET_ADDRSTRLEN]{};
            if (::inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) {
                resolvedIp = ipBuf;
            }
            ::freeaddrinfo(res);
        }
    }
    if (resolvedIp.empty()) return;

    std::lock_guard<std::mutex> lk(mu_);
    // Idempotente: re-configurar con los mismos datos reiniciaba el relay
    // (y el banner "Reconectando") cada ~13 s sin cambiar nada.
    if (udpRelayIp_ == resolvedIp && udpRelayPort_ == relayPort &&
        udpRelayToken_ == roomToken && udpRelayActive_) {
        return;
    }
    udpRelayIp_ = resolvedIp;
    udpRelayPort_ = relayPort;
    udpRelayToken_ = roomToken;
    udpRelayActive_ = false;
    lastUdpRelayRecvMs_ = 0;
    lastUdpRelayKeepaliveMs_ = 0;
    RB_LOGI("Configured UDP Relay %s:%d token=%u", resolvedIp.c_str(), relayPort, roomToken);
}

std::string RollbackEngine::discoveredPublicEndpoint() const {
    std::lock_guard<std::mutex> lk(mu_);
    if (discoveredPubHost_.empty() || discoveredPubPort_ <= 0) return "";
    return discoveredPubHost_ + ":" + std::to_string(discoveredPubPort_);
}

void RollbackEngine::sendStunProbes() {
    int fd = -1;
    {
        std::lock_guard<std::mutex> lk(mu_);
        fd = udpFd_;
        lastStunProbeMs_ = nowMs();
    }
    if (fd < 0) return;

    // Paquete RFC 5389 STUN Binding Request (20 bytes exactos)
    static const uint8_t kStunReq[20] = {
        0x00, 0x01, // Binding Request
        0x00, 0x00, // Message Length = 0
        0x21, 0x12, 0xA4, 0x42, // Magic Cookie
        0x49, 0x58, 0x47, 0x47, 0x50, 0x4F, 0x32, 0x30, 0x32, 0x36, 0x00, 0x01
    };
    struct StunServer { const char* ip; uint16_t port; };
    static const StunServer kServers[] = {
        {"74.125.250.129", 19302}, // stun.l.google.com
        {"162.159.207.0",   3478}, // stun.cloudflare.com
    };
    for (const auto& srv : kServers) {
        sockaddr_in dst{};
        dst.sin_family = AF_INET;
        dst.sin_port = htons(srv.port);
        if (::inet_pton(AF_INET, srv.ip, &dst.sin_addr) == 1) {
            ::sendto(fd, kStunReq, sizeof(kStunReq), 0,
                     reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
        }
    }
}

void RollbackEngine::closeUdpSocket() {
    if (udpFd_ >= 0) {
        ::close(udpFd_);
        udpFd_ = -1;
    }
    udpBoundPort_ = 0;
    udpDirect_ = false;
    udpRelayActive_ = false;
    udpRelayIp_.clear();
    udpRelayPort_ = 0;
    udpRelayToken_ = 0;
    discoveredPubHost_.clear();
    discoveredPubPort_ = 0;
    learnedPeerHost_.clear();
    learnedPeerPort_ = 0;
}

static bool parseStunMappedAddress(const uint8_t* buf, size_t len,
                                   std::string& outIp, int& outPort) {
    // RFC 5389 Binding Success Response = 0x0101 + magic cookie 0x2112A442
    if (!buf || len < 28) return false;
    if (buf[0] != 0x01 || buf[1] != 0x01) return false;
    if (buf[4] != 0x21 || buf[5] != 0x12 || buf[6] != 0xA4 || buf[7] != 0x42) return false;

    size_t pos = 20;
    while (pos + 4 <= len) {
        uint16_t attrType = (static_cast<uint16_t>(buf[pos]) << 8) | buf[pos + 1];
        uint16_t attrLen  = (static_cast<uint16_t>(buf[pos + 2]) << 8) | buf[pos + 3];
        pos += 4;
        if (pos + attrLen > len) break;

        if ((attrType == 0x0020 || attrType == 0x0001) && attrLen >= 8 && buf[pos + 1] == 0x01) {
            uint16_t port = (static_cast<uint16_t>(buf[pos + 2]) << 8) | buf[pos + 3];
            uint8_t ipBytes[4] = {buf[pos + 4], buf[pos + 5], buf[pos + 6], buf[pos + 7]};
            if (attrType == 0x0020) { // XOR-MAPPED-ADDRESS
                port ^= 0x2112;
                ipBytes[0] ^= 0x21;
                ipBytes[1] ^= 0x12;
                ipBytes[2] ^= 0xA4;
                ipBytes[3] ^= 0x42;
            }
            char ipStr[INET_ADDRSTRLEN]{};
            if (::inet_ntop(AF_INET, ipBytes, ipStr, sizeof(ipStr))) {
                outIp = ipStr;
                outPort = static_cast<int>(port);
                return outPort > 0;
            }
        }
        pos += (attrLen + 3) & ~size_t(3);
    }
    return false;
}

void RollbackEngine::pollUdp() {
    if (udpFd_ < 0) return;

    // Reenviar sonda STUN cada 2.5 s mientras no tengamos IP pública descubierta
    uint32_t now = nowMs();
    bool needStun = false;
    bool needPunch = false;
    bool needRelayPing = false;
    std::string pHost, lHost, rIp;
    int pPort = 0, lPort = 0, rPort = 0;
    uint32_t rTok = 0;
    {
        std::lock_guard<std::mutex> lk(mu_);
        if (discoveredPubHost_.empty() && (now - lastStunProbeMs_ > 2500)) {
            needStun = true;
        }
        if (playerCount_ == 2 && !udpDirect_ && (now - lastPunchMs_ > 120) &&
            ((!peerHost_.empty() && peerPort_ > 0) || (!peerLocalHost_.empty() && peerLocalPort_ > 0))) {
            needPunch = true;
            lastPunchMs_ = now;
            pHost = peerHost_;
            pPort = peerPort_;
            lHost = peerLocalHost_;
            lPort = peerLocalPort_;
        }
        if ((!udpDirect_ || playerCount_ > 2) && !udpRelayIp_.empty() && udpRelayPort_ > 0 && udpRelayToken_ != 0 &&
            (!udpRelayActive_ && (now - lastUdpRelayKeepaliveMs_ > 400))) {
            needRelayPing = true;
            lastUdpRelayKeepaliveMs_ = now;
            rIp = udpRelayIp_;
            rPort = udpRelayPort_;
            rTok = udpRelayToken_;
        }
    }
    if (needStun) sendStunProbes();
    if (needRelayPing) {
        uint8_t wrap[8 + sizeof(RollbackPacket)]{};
        wrap[0] = 'I'; wrap[1] = 'X'; wrap[2] = 'U'; wrap[3] = 1;
        std::memcpy(wrap + 4, &rTok, 4);
        RollbackPacket ping{};
        ping.magic = kPacketMagic;
        ping.type = kTypePing;
        ping.slot = static_cast<uint8_t>(localSlot_);
        ping.timestampMs = now;
        std::memcpy(wrap + 8, &ping, sizeof(ping));
        sockaddr_in dst{};
        dst.sin_family = AF_INET;
        dst.sin_port = htons(static_cast<uint16_t>(rPort));
        if (::inet_pton(AF_INET, rIp.c_str(), &dst.sin_addr) == 1) {
            ::sendto(udpFd_, wrap, sizeof(wrap), 0,
                     reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
        }
    }
    if (needPunch) {
        RollbackPacket ping{};
        ping.magic = kPacketMagic;
        ping.type = kTypePing;
        ping.slot = static_cast<uint8_t>(localSlot_);
        ping.timestampMs = now;
        auto sendTo = [&](const std::string& h, int p) {
            if (h.empty() || p <= 0) return;
            sockaddr_in dst{};
            dst.sin_family = AF_INET;
            dst.sin_port = htons(static_cast<uint16_t>(p));
            if (::inet_pton(AF_INET, h.c_str(), &dst.sin_addr) == 1) {
                ::sendto(udpFd_, &ping, sizeof(ping), 0,
                         reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
            }
        };
        sendTo(pHost, pPort);
        // Port-prediction ampliado para CGNAT móvil secuencial (-2..+8)
        if (!pHost.empty() && pPort > 1024 && pPort < 65525) {
            for (int delta = -2; delta <= 8; ++delta) {
                if (delta != 0) sendTo(pHost, pPort + delta);
            }
        }
        sendTo(lHost, lPort);
    }

    uint8_t buf[256];
    sockaddr_in from{};
    socklen_t fromLen = sizeof(from);
    for (int i = 0; i < 32; ++i) {
        fromLen = sizeof(from);
        ssize_t n = ::recvfrom(udpFd_, buf, sizeof(buf), 0,
                               reinterpret_cast<sockaddr*>(&from), &fromLen);
        if (n <= 0) break;

        // 1. Verificar si es respuesta STUN RFC 5389 (descubre IP:puerto público tras NAT 4G)
        std::string stunIp;
        int stunPort = 0;
        if (parseStunMappedAddress(buf, static_cast<size_t>(n), stunIp, stunPort)) {
            std::lock_guard<std::mutex> lk(mu_);
            discoveredPubHost_ = stunIp;
            discoveredPubPort_ = stunPort;
            continue;
        }

        // 1b. Paquete desde Direct UDP Relay ("IXU\x01" + token 4B + RollbackPacket)
        if (n >= static_cast<ssize_t>(8 + sizeof(RollbackPacketV1)) &&
            buf[0] == 'I' && buf[1] == 'X' && buf[2] == 'U' && buf[3] == 1) {
            uint32_t rxTok = 0;
            std::memcpy(&rxTok, buf + 4, 4);
            bool tokOk = false;
            bool newlyLocked = false;
            {
                std::lock_guard<std::mutex> lk(mu_);
                if (udpRelayToken_ != 0 && rxTok == udpRelayToken_) {
                    tokOk = true;
                    const uint8_t ptype = buf[10];
                    if (ptype == kTypeInput || ptype == kTypePong) {
                        if (!udpRelayActive_) newlyLocked = true;
                        udpRelayActive_ = true;
                        lastUdpRelayRecvMs_ = nowMs();
                    }
                }
            }
            if (newlyLocked) {
                RB_LOGI("Direct UDP Relay LOCKED (%s:%d)", udpRelayIp_.c_str(), udpRelayPort_);
            }
            if (tokOk) {
                ingestRemotePacket(buf + 8, static_cast<size_t>(n - 8), true, true);
            }
            continue;
        }

        // 2. Paquete GGPO directo del rival -> aprender IP:puerto real y activar UDP Directo
        //    (exclusivamente en partidas 2J; en 3-4J se mantiene Relay UDP/WS multi-peer).
        if (static_cast<size_t>(n) == sizeof(RollbackPacket) ||
            static_cast<size_t>(n) == sizeof(RollbackPacketV1)) {
            char fromIp[INET_ADDRSTRLEN]{};
            ::inet_ntop(AF_INET, &from.sin_addr, fromIp, sizeof(fromIp));
            int fromPort = ntohs(from.sin_port);
            bool newlyDirect = false;
            bool allowDirect = false;
            {
                std::lock_guard<std::mutex> lk(mu_);
                if (playerCount_ == 2) {
                    allowDirect = true;
                    if (!udpDirect_) newlyDirect = true;
                    udpDirect_ = true;
                    lastUdpRecvMs_ = nowMs();
                    if (fromPort > 0 && fromIp[0] != '\0') {
                        learnedPeerHost_ = fromIp;
                        learnedPeerPort_ = fromPort;
                    }
                }
            }
            if (newlyDirect) {
                RB_LOGI("P2P UDP DIRECT LOCKED (%s:%d)", fromIp, fromPort);
            }
            ingestRemotePacket(buf, static_cast<size_t>(n), allowDirect, false);
        }
    }
}

void RollbackEngine::ingestRemotePacket(const uint8_t* data, size_t len,
                                        bool fromUdp, bool fromUdpRelay) {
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

    // En 3-4J validamos UDP por slot: solo descartamos paquetes WS rezagados de un slot
    // si ESE MISMO slot ya está llegando por UDP (<2.5s), evitando cortar a J3/J4 si
    // su red bloquea UDP pero J2 sí está en Direct UDP Relay.
    const int rxSlot = static_cast<int>(pkt.slot);
    if (fromUdp && rxSlot >= 0 && rxSlot < kMaxPlayers && rxSlot != localSlot_) {
        lastSlotUdpRecvMs_[rxSlot] = now;
    }
    if (!fromUdp) {
        if (playerCount_ == 2 && (udpDirect_ || udpRelayActive_)) {
            return;
        }
        if (playerCount_ > 2 && rxSlot >= 0 && rxSlot < kMaxPlayers &&
            lastSlotUdpRecvMs_[rxSlot] != 0 && (now - lastSlotUdpRecvMs_[rxSlot] < 2500)) {
            return;
        }
    }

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
        // Responder pong rápido por el mismo transporte UDP (Relay IXU\x01 o P2P directo)
        if (udpFd_ >= 0) {
            RollbackPacket pong = pkt;
            pong.type = kTypePong;
            pong.slot = static_cast<uint8_t>(localSlot_);
            if (fromUdpRelay && !udpRelayIp_.empty() && udpRelayPort_ > 0 && udpRelayToken_ != 0) {
                uint8_t wrap[8 + sizeof(RollbackPacket)]{};
                wrap[0] = 'I'; wrap[1] = 'X'; wrap[2] = 'U'; wrap[3] = 1;
                std::memcpy(wrap + 4, &udpRelayToken_, 4);
                std::memcpy(wrap + 8, &pong, sizeof(pong));
                sockaddr_in dst{};
                dst.sin_family = AF_INET;
                dst.sin_port = htons(static_cast<uint16_t>(udpRelayPort_));
                if (::inet_pton(AF_INET, udpRelayIp_.c_str(), &dst.sin_addr) == 1) {
                    ::sendto(udpFd_, wrap, sizeof(wrap), 0,
                             reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
                }
            } else {
                const std::string& dstH = !learnedPeerHost_.empty() ? learnedPeerHost_ : peerHost_;
                int dstP = learnedPeerPort_ > 0 ? learnedPeerPort_ : peerPort_;
                if (!dstH.empty() && dstP > 0) {
                    sockaddr_in dst{};
                    dst.sin_family = AF_INET;
                    dst.sin_port = htons(static_cast<uint16_t>(dstP));
                    if (::inet_pton(AF_INET, dstH.c_str(), &dst.sin_addr) == 1) {
                        ::sendto(udpFd_, &pong, sizeof(pong), 0,
                                 reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
                    }
                }
            }
        }
        return;
    }

    if (pkt.type != kTypeInput) return;
    int slot = static_cast<int>(pkt.slot);
    if (slot < 0 || slot >= kMaxPlayers || slot == localSlot_) return;
    if (slot >= playerCount_) {
        // Defensa en profundidad 3-4J: si llega paquete de J3/J4 antes del rb_sync,
        // expandir automáticamente playerCount_ y desactivar P2P 1-a-1.
        for (int p = playerCount_; p <= slot; ++p) {
            if (p == localSlot_) continue;
            remoteNewestFrame_[p] = currentFrame_ - 1;
            lastConfirmedMask_[p] = 0;
            lastRemoteRecvMs_[p] = now;
            lastRemoteTs_[p] = 0;
            remoteReportedLag_[p] = 0;
            remoteHasLag_[p] = false;
            slotStalled_[p] = false;
        }
        playerCount_ = slot + 1;
        if (playerCount_ > 2) udpDirect_ = false;
    }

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
    if (hasEcho && (pkt.flags & 2) != 0) {
        remoteReportedLag_[slot] = static_cast<int32_t>(pkt.localAdvantage);
        remoteHasLag_[slot] = true;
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

    // Si el anfitrión estaba en SyncHold esperando a que el invitado cargara el snapshot
    // pesado (PS1/N64/PSP), liberar al instante cuando llegue su primer paquete sincronizado.
    if (syncHoldActive_ &&
        pkt.frame >= (syncHoldFrame_ - 8) &&
        pkt.frame <= (syncHoldFrame_ + 64)) {
        syncHoldActive_ = false;
        lastResyncReqMs_ = now;
        RB_LOGI("SyncHold liberado en frame=%d (rx slot=%d frame=%d)", syncHoldFrame_, slot, pkt.frame);
    }

    // Resync SOLO por CRC mismatch o divergencia irrecuperable (abajo), nunca por
    // flag/wasStalled/gap: con maxRollback=10 esos disparaban snapshot de MBs
    // cada 4-6 s y congelaban el host en SyncHold. El flag de paquete queda
    // como informativo (se limpia en el bloque CRC).
    const int32_t frameGap = std::abs(pkt.frame - currentFrame_);
    const int32_t gapLimit = heavyCore_ ? (maxRollback_ + 45) : (maxRollback_ + 20);
    const uint32_t resyncCooldownMs = heavyCore_ ? 14000u : 8000u;
    (void)wasStalled;
    (void)frameGap;
    (void)gapLimit;
    (void)resyncCooldownMs;

    const int maxCount = hasEcho ? kPacketRedundancy : kLegacyPacketRedundancy;
    int count = std::clamp<int>(pkt.inputCount, 1, maxCount);
    const int32_t oldestRx = pkt.frame - (count - 1);
    bool unrecoverableDivergence = false;

    // 1. Detectar hueco permanente de paquetes (pérdida > 12 frames = >200 ms):
    //    si el paquete más viejo recibido ya dejó atrás frames sin confirmar del mismo slot,
    //    esos frames nunca llegarán y los mundos divergen ("yo vivo / tú muerto").
    if (!syncHoldActive_ &&
        remoteNewestFrame_[slot] >= currentFrame_ - kInputHistorySize + 16 &&
        oldestRx > remoteNewestFrame_[slot] + 1) {
        for (int32_t missed = remoteNewestFrame_[slot] + 1; missed < oldestRx; ++missed) {
            if (missed < currentFrame_ - maxRollback_) {
                unrecoverableDivergence = true;
                break;
            }
        }
    }

    for (int i = 0; i < count; ++i) {
        int32_t f = pkt.frame - i;
        if (f < 0 || f < currentFrame_ - kInputHistorySize + 4) continue;
        auto& h = history_[f % kInputHistorySize];
        if (h.frame != f) {
            h = FrameInputs{};
            h.frame = f;
        }
        // 2. Detectar misprediction tardía fuera de la ventana de rollback:
        //    si ya simulamos el frame f con una predicción distinta y ya salió del stateRing,
        //    NO se puede hacer rollback -> forzar resync inmediato del Host!
        if (!syncHoldActive_ &&
            f < currentFrame_ - maxRollback_ &&
            !h.confirmed[slot] &&
            h.predicted[slot] != pkt.inputs[i]) {
            unrecoverableDivergence = true;
        }
        h.masks[slot] = pkt.inputs[i];
        h.confirmed[slot] = true;
        if (f > remoteNewestFrame_[slot]) {
            remoteNewestFrame_[slot] = f;
            lastConfirmedMask_[slot] = pkt.inputs[i];
        }
    }

    if (unrecoverableDivergence && (now - lastResyncReqMs_ > (heavyCore_ ? 7000u : 3500u))) {
        desyncCount_++;
        needsResync_ = true;
        lastResyncReqMs_ = now;
        RB_LOGI("Divergencia irrecuperable detectada (slot=%d frame=%d cur=%d) -> resync",
                slot, pkt.frame, currentFrame_);
    }

    // 3. Verificación CRC32 multi-checkpoint (anillo de 8 checkpoints):
    //    - Núcleos 2D: savestate cada 60 frames (1 s)
    //    - Núcleos 3D pesados (PS1/N64): solo System RAM pura cada 180 frames (3 s, 0 falsos positivos)
    if (!syncHoldActive_ && pkt.checksum != 0 && pkt.ackFrame >= 60) {
        remoteChecksumFrame_ = pkt.ackFrame;
        remoteChecksum_ = pkt.checksum;
        uint32_t localCrc = 0;
        const uint32_t crcCooldownMs = heavyCore_ ? 9000u : 4000u;
        if (lookupChecksumLocked(pkt.ackFrame, localCrc) &&
            localCrc != 0 &&
            localCrc != pkt.checksum &&
            (now - lastResyncReqMs_ > crcCooldownMs)) {
            desyncCount_++;
            needsResync_ = true;
            lastResyncReqMs_ = now;
            RB_LOGI("Desync CRC32 detectado en frame=%d (local=%08x != remote=%08x) -> resync",
                    pkt.ackFrame, localCrc, pkt.checksum);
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
    syncHoldActive_ = false;
    lockTicks_ = 0;
    windowStallTicks_ = 0;
    remoteChecksumFrame_ = -1;
    remoteChecksum_ = 0;
    lastLocalChecksumFrame_ = -1;
    lastLocalChecksum_ = 0;
    crcHead_ = 0;
    for (int i = 0; i < kCrcHistorySize; ++i) {
        crcHistory_[i] = CrcEntry{};
    }
    const uint32_t now = nowMs();
    lastResyncReqMs_ = now;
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
        h.predicted[localSlot_] = 0;
        h.confirmed[localSlot_] = true;
    }
    lastRecordedLocalFrame_ = currentFrame_ + inputDelay_ - 1;
    remoteNewestFrame_[localSlot_] = lastRecordedLocalFrame_;
    if (stateData && stateSize > 0) {
        auto& slot = stateRing_[currentFrame_ % ringCap_];
        slot.frame = currentFrame_;
        slot.data.assign(stateData, stateData + stateSize);
        slot.crc = heavyCore_ ? 0u : crc32(stateData, stateSize);
    }
}

void RollbackEngine::recordChecksumLocked(int32_t frame, uint32_t crc) {
    if (frame < 0 || crc == 0) return;
    crcHistory_[crcHead_] = CrcEntry{frame, crc};
    crcHead_ = (crcHead_ + 1) % kCrcHistorySize;
    lastLocalChecksumFrame_ = frame;
    lastLocalChecksum_ = crc;
}

bool RollbackEngine::lookupChecksumLocked(int32_t frame, uint32_t& outCrc) const {
    if (frame < 0) return false;
    for (int i = 0; i < kCrcHistorySize; ++i) {
        if (crcHistory_[i].frame == frame && crcHistory_[i].crc != 0) {
            outCrc = crcHistory_[i].crc;
            return true;
        }
    }
    return false;
}

void RollbackEngine::recordLocalInput(int32_t targetFrame, uint16_t mask) {
    // Registro INMUTABLE y SIN HUECOS:
    // - Si autoDelay sube (+1), rellena TODOS los frames intermedios (lastRecordedLocalFrame_+1..targetFrame)
    //   para evitar huecos no transmitidos.
    // - Si autoDelay baja (-1), NUNCA sobrescribe un frame ya grabado/enviado (<= lastRecordedLocalFrame_).
    if (targetFrame <= lastRecordedLocalFrame_) {
        return;
    }
    int32_t startF = (lastRecordedLocalFrame_ >= 0) ? (lastRecordedLocalFrame_ + 1) : targetFrame;
    if (targetFrame - startF > 32) {
        startF = targetFrame;
    }
    for (int32_t f = startF; f <= targetFrame; ++f) {
        auto& h = history_[f % kInputHistorySize];
        if (h.frame != f) {
            h = FrameInputs{};
            h.frame = f;
        }
        h.masks[localSlot_] = mask;
        h.predicted[localSlot_] = mask;
        h.confirmed[localSlot_] = true;
    }
    lastRecordedLocalFrame_ = targetFrame;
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
    auto& slot = stateRing_[frame % ringCap_];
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
    pkt.flags = (needsResync_ ? 1 : 0) | 2; // bit1 = localAdvantage válido (GGPO timesync)
    pkt.timestampMs = nowMs();
    pkt.echoTimestampMs = echoTs;
    int32_t myLag = std::clamp<int32_t>(currentFrame_ - minRemote, -60, 60);
    pkt.localAdvantage = static_cast<int8_t>(myLag);
    pkt.reserved = 0;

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
    bool sentRelayUdp = false;
    if (udpFd_ >= 0) {
        auto trySendUdp = [&](const std::string& h, int p) -> bool {
            if (h.empty() || p <= 0) return false;
            sockaddr_in dst{};
            dst.sin_family = AF_INET;
            dst.sin_port = htons(static_cast<uint16_t>(p));
            if (::inet_pton(AF_INET, h.c_str(), &dst.sin_addr) == 1) {
                ssize_t w = ::sendto(udpFd_, &pkt, sizeof(pkt), 0,
                                     reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
                return w == static_cast<ssize_t>(sizeof(pkt));
            }
            return false;
        };
        if (playerCount_ == 2) {
            if (!learnedPeerHost_.empty() && learnedPeerPort_ > 0) {
                sentUdp = trySendUdp(learnedPeerHost_, learnedPeerPort_);
            } else {
                if (trySendUdp(peerHost_, peerPort_)) sentUdp = true;
                if (trySendUdp(peerLocalHost_, peerLocalPort_)) sentUdp = true;
            }
        }
        // Nivel 2: Direct UDP Relay del servidor (60B, 0 Cloudflare / 0 TCP HOL) — soporta 2-4J en estrella
        if ((!udpDirect_ || playerCount_ > 2) && !udpRelayIp_.empty() && udpRelayPort_ > 0 && udpRelayToken_ != 0) {
            uint8_t wrap[8 + sizeof(RollbackPacket)]{};
            wrap[0] = 'I'; wrap[1] = 'X'; wrap[2] = 'U'; wrap[3] = 1;
            std::memcpy(wrap + 4, &udpRelayToken_, 4);
            std::memcpy(wrap + 8, &pkt, sizeof(pkt));
            sockaddr_in dst{};
            dst.sin_family = AF_INET;
            dst.sin_port = htons(static_cast<uint16_t>(udpRelayPort_));
            if (::inet_pton(AF_INET, udpRelayIp_.c_str(), &dst.sin_addr) == 1) {
                ssize_t w = ::sendto(udpFd_, wrap, sizeof(wrap), 0,
                                     reinterpret_cast<sockaddr*>(&dst), sizeof(dst));
                sentRelayUdp = (w == static_cast<ssize_t>(sizeof(wrap)));
            }
        }
    }

    // Nivel 1 (P2P UDP 2J) o Nivel 2 (Direct UDP Relay) activos -> CERO tráfico TCP WebSocket!
    // En 3-4J solo omitimos WebSocket si TODOS los rivales activos están respondiendo por UDP Relay.
    uint32_t now = nowMs();
    if (udpDirect_ && (now - lastUdpRecvMs_ > 1500)) {
        udpDirect_ = false;
    }
    if (udpRelayActive_ && (now - lastUdpRelayRecvMs_ > 1500)) {
        udpRelayActive_ = false;
    }
    bool allRemoteOnUdp = false;
    if (playerCount_ == 2) {
        allRemoteOnUdp = (sentUdp && udpDirect_) || (sentRelayUdp && udpRelayActive_);
    } else if (sentRelayUdp && udpRelayActive_) {
        allRemoteOnUdp = true;
        for (int p = 0; p < playerCount_; ++p) {
            if (p == localSlot_ || slotStalled_[p]) continue;
            if (lastSlotUdpRecvMs_[p] == 0 || (now - lastSlotUdpRecvMs_[p] > 1500)) {
                allRemoteOnUdp = false;
                break;
            }
        }
    }
    if (!allRemoteOnUdp) {
        const uint16_t curMask = pkt.inputs[0];
        const bool inputChanged = (curMask != lastSentLocalMask_);
        const bool throttleTcp = (pingMs_ >= 90) && !inputChanged &&
                                 ((newestFrame - lastRelaySentFrame_) < 2);
        if (!throttleTcp && relaySendFn) {
            lastSentLocalMask_ = curMask;
            lastRelaySentFrame_ = newestFrame;
            relaySendFn(reinterpret_cast<const uint8_t*>(&pkt), sizeof(pkt));
        }
    }
}

int RollbackEngine::stepSimulation(uint16_t localMask,
                                   const SaveStateFn& saveFn,
                                   const LoadStateFn& loadFn,
                                   const StepFrameFn& stepFn,
                                   const SendPacketFn& relaySendFn,
                                   const RamHashFn& ramHashFn) {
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

        // 0. SyncHold activo (núcleos pesados PS1/N64/PSP esperando confirmación tras subir snapshot):
        //    mantiene UDP/WS vivos sin adelantar el reloj para arrancar en frameGap = 0.
        const uint32_t now = nowMs();
        if (syncHoldActive_) {
            if ((now - syncHoldStartMs_) >= syncHoldMaxMs_) {
                syncHoldActive_ = false;
                lastResyncReqMs_ = now;
                RB_LOGI("SyncHold timeout (%ums) en frame=%d", syncHoldMaxMs_, syncHoldFrame_);
            } else {
                int32_t holdInputFrame = currentFrame_ + inputDelay_;
                recordLocalInput(holdInputFrame, 0);
                sendInputPacketLocked(std::max(holdInputFrame, lastRecordedLocalFrame_), relaySendFn);
                 return 10;
            }
        }

        // 1. Auto-ajuste suave de inputDelay en datos móviles (cada 1.5 s) para fluidez sin teleport.
        //    En núcleos pesados 3D (PS1/N64/PSP), piso de 3f + margen de 1f extra para evitar
        //    rollbacks frecuentes que vacían el JIT dynarec y serializan estados multi-MB.
        if (autoDelay_ && pingMs_ > 0 && (now - lastAutoDelayMs_ >= 1500)) {
            lastAutoDelayMs_ = now;
            int32_t oneWayBudget = (pingMs_ / 2) + jitterMs_ + (heavyCore_ ? 14 : 0);
            const int minDelay = heavyCore_ ? 3 : 1;
            int targetDelay = minDelay;
            if (oneWayBudget > 150) targetDelay = 6;
            else if (oneWayBudget > 115) targetDelay = 5;
            else if (oneWayBudget > 85) targetDelay = 4;
            else if (oneWayBudget > 60) targetDelay = std::max(minDelay, 3);
            else if (oneWayBudget > 35) targetDelay = std::max(minDelay, 2);
            if (targetDelay > inputDelay_) {
                inputDelay_ = std::min(6, inputDelay_ + 1);
            } else if (targetDelay < inputDelay_ && (now - lastDelayDecreaseMs_ >= 3000)) {
                // Histéresis: bajar solo cada 3 s para no oscilar con jitter.
                lastDelayDecreaseMs_ = now;
                inputDelay_ = std::max(minDelay, inputDelay_ - 1);
            }
        }

        // 2. Registrar entrada local inmutable en (currentFrame_ + inputDelay_) y enviarla al rival
        int32_t inputFrame = currentFrame_ + inputDelay_;
        recordLocalInput(inputFrame, localMask);
        sendInputPacketLocked(std::max(inputFrame, lastRecordedLocalFrame_), relaySendFn);

        // 3. Evaluar salud de rivales: NUNCA congelar si un rival cambia Wi-Fi <-> Datos o sale de la app
        int32_t minRemote = currentFrame_;
        int32_t peerLagRef = 0;
        bool hasPeerLag = false;
        bool anyActiveRemote = false;
        bool anyStalled = false;
        for (int p = 0; p < playerCount_; ++p) {
            if (p == localSlot_) continue;
            uint32_t silentMs = now - lastRemoteRecvMs_[p];
            if (silentMs > kPeerNeutralMs) {
                lastConfirmedMask_[p] = 0;
            }
            if (silentMs > kPeerStallMs) {
                slotStalled_[p] = true;
                anyStalled = true;
                continue;
            }
            if (remoteNewestFrame_[p] >= 0) {
                if (!anyActiveRemote || remoteNewestFrame_[p] < minRemote) {
                    minRemote = remoteNewestFrame_[p];
                    peerLagRef = remoteReportedLag_[p];
                    hasPeerLag = remoteHasLag_[p];
                }
                anyActiveRemote = true;
            }
        }
        peerStalled_ = anyStalled;

        // 3b. Regla dura GGPO anti-desync: si el rival está vivo (<650 ms) y estamos a punto de
        //     expulsar un frame sin confirmar del stateRing (currentFrame - confirmedFrame >= maxRollback),
        //     esperar brevemente (máx. 180 ticks ~3 s) en vez de sobrescribir el ring y desincronizar!
        //     La ventana de 10f absorbe RTT 120 ms + jitter; resync solo por stall extremo o CRC.
        if (anyActiveRemote && !anyStalled && (currentFrame_ - confirmedFrame_) >= (ringCap_ - 2)) {
            // ANTI-DEADLOCK: con currentFrame_ congelado, sendInputPacketLocked
            // se estrangula (targetFrame <= lastRelaySentFrame_) y el peer nunca
            // recibe frames nuevos -> confirmed no avanza -> stall eterno.
            // Avanzar 1 de cada 4 ticks (no 180): registrar + enviar frame+1
            // monotono para que advanceConfirmed (history local) y el peer confirmen.
            int32_t forceFrame = std::max({inputFrame, lastRecordedLocalFrame_, lastRelaySentFrame_}) + 1;
            if ((windowStallTicks_++ % 4) != 0) {
                recordLocalInput(forceFrame, localMask);
                sendInputPacketLocked(forceFrame, relaySendFn);
                 return 6;
            }
            windowStallTicks_ = 0;
            // Si superó 180 ticks (~3 s) sin confirmarse, liberar para no congelar y pedir resync limpio
            if (now - lastResyncReqMs_ > (heavyCore_ ? 25000u : 12000u)) {
                needsResync_ = true;
                lastResyncReqMs_ = now;
            }
            windowStallTicks_ = 0;
        } else {
            windowStallTicks_ = 0;
        }

        // 4. Comprobar si algún frame pasado tuvo misprediction respecto a lo predicho
        rollbackFrom = findEarliestMispredictionLocked();
        targetFrame = currentFrame_;

        // 5. GGPO Time-Sync REAL (ventaja RELATIVA entre relojes):
        //    relAdv = (myLag - peerLag) / 2 cancela completamente el RTT simétrico (incluso 300 ms!),
        //    de modo que AMBOS dispositivos corren a 60.0 FPS bloqueados sin audio cortado ni tirones.
        if (anyActiveRemote) {
            int32_t myLag = currentFrame_ - minRemote;
            int32_t relAdv = hasPeerLag
                ? ((myLag - peerLagRef) / 2)
                : std::max<int32_t>(0, myLag - ((pingMs_ / 33) + 2));
            lastRelativeAdvantage_ = relAdv;

            if (relAdv > maxRollback_) {
                // No freeze total: con relAdv>10 AMBOS lados se congelan
                // esperando al otro (deadlock mutuo). Avanzar 1 de cada 4
                // ticks mantiene el reloj vivo y deja que el peer recupere.
                lockTicks_ = 0;
                if ((windowStallTicks_++ % 4) != 0) {
                    int32_t forceFrame = std::max({inputFrame, lastRecordedLocalFrame_, lastRelaySentFrame_}) + 1;
                    recordLocalInput(forceFrame, localMask);
                    sendInputPacketLocked(forceFrame, relaySendFn);
                     return 4;
                }
                windowStallTicks_ = 0;
            } else {
                lockTicks_ = 0;
                if (relAdv >= 4) {
                    pacingDelayMs = 2;
                } else if (relAdv >= 2) {
                    pacingDelayMs = 1;
                }
            }
        } else {
            lockTicks_ = 0;
            lastRelativeAdvantage_ = 0;
        }
    }

    // 4. EJECUTAR ROLLBACK REAL (si hubo misprediction)
    if (rollbackFrom >= 0 && rollbackFrom < targetFrame) {
        const auto& saved = stateRing_[rollbackFrom % ringCap_];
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
                // En f == rollbackFrom acabamos de restaurar exactamente ese estado: evitar
                // re-serializar 4.5 MB redundantes en PS1/N64/PSP.
                if (f > rollbackFrom) {
                    saveRingState(f, saveFn);
                }
                stepFn(/*isRollback=*/true);
            }
        } else {
            // Si el ring ya no tenía el estado para rollbackFrom, NO ignorar silenciosamente:
            // pedir resync autoritativo para evitar mundos paralelos ("yo vivo / tú muerto").
            std::lock_guard<std::mutex> lk(mu_);
            uint32_t nowMiss = nowMs();
            if (nowMiss - lastResyncReqMs_ > (heavyCore_ ? 7000u : 3500u)) {
                desyncCount_++;
                needsResync_ = true;
                lastResyncReqMs_ = nowMiss;
            }
        }
    }

    // 5. Avanzar confirmedFrame_ hasta el último frame con todos los jugadores confirmados
    bool allConfirmedUpToCurrent = false;
    int32_t frameToRun = 0;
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
            // Núcleos 2D deterministas: verificar CRC32 cada 60 frames (1 s) en anillo de 8 checkpoints
            if (!heavyCore_ && confirmedFrame_ > 0 && (confirmedFrame_ % 60) == 0) {
                auto& s = stateRing_[confirmedFrame_ % ringCap_];
                if (s.frame == confirmedFrame_ &&
                    !s.data.empty() &&
                    s.data.size() < (1024u * 1024u)) {
                    s.crc = crc32(s.data.data(), s.data.size());
                    recordChecksumLocked(confirmedFrame_, s.crc);
                    uint32_t nowCrc = nowMs();
                    if (remoteChecksumFrame_ == confirmedFrame_ &&
                        remoteChecksum_ != 0 &&
                        remoteChecksum_ != s.crc &&
                        (nowCrc - lastResyncReqMs_ > 4000)) {
                        desyncCount_++;
                        needsResync_ = true;
                        lastResyncReqMs_ = nowCrc;
                    }
                }
            }
        }

        // Guardar predicciones usadas para currentFrame_ antes de ejecutar retro_run()
        frameToRun = currentFrame_;
        simFrame_ = currentFrame_;
        auto& h = history_[currentFrame_ % kInputHistorySize];
        if (h.frame != currentFrame_) {
            h = FrameInputs{};
            h.frame = currentFrame_;
        }
        bool curAllConfirmed = true;
        for (int p = 0; p < playerCount_; ++p) {
            h.predicted[p] = getInputFor(currentFrame_, p);
            if (!h.confirmed[p]) curAllConfirmed = false;
        }
        allConfirmedUpToCurrent = (confirmedFrame_ >= currentFrame_ - 1) && curAllConfirmed;
    }

    // 6. Guardar snapshot del frame actual en el ring-buffer y ejecutar 1 frame visible
    saveRingState(frameToRun, saveFn);
    stepFn(/*isRollback=*/false);
    // 6b. Núcleos 3D pesados (PS1/N64): cada 180 frames (3 s) cuando TODOS los inputs hasta este
    //     frame están 100% confirmados, verificar CRC32 de la System RAM pura (psxM = 2 MB en PS1,
    //     sin padding SPU/GPU) -> detecta desync real ("yo vivo / tú muerto") con 0 falsos positivos!
    if (heavyCore_ &&
        ramHashFn &&
        allConfirmedUpToCurrent &&
        frameToRun > 0 &&
        (frameToRun % 60) == 0) {
        uint32_t ramCrc = ramHashFn();
        if (ramCrc != 0) {
            std::lock_guard<std::mutex> lk(mu_);
            recordChecksumLocked(frameToRun, ramCrc);
            uint32_t nowCrc = nowMs();
            if (remoteChecksumFrame_ == frameToRun &&
                remoteChecksum_ != 0 &&
                remoteChecksum_ != ramCrc &&
                (nowCrc - lastResyncReqMs_ > 4000)) {
                desyncCount_++;
                needsResync_ = true;
                lastResyncReqMs_ = nowCrc;
                RB_LOGI("Desync System RAM detectado en PS1/3D frame=%d (local=%08x != remote=%08x) -> resync",
                        frameToRun, ramCrc, remoteChecksum_);
            }
        }
    }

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
    s.frameAdvantage = lastRelativeAdvantage_;
    s.pingMs = pingMs_;
    s.jitterMs = jitterMs_;
    s.rollbackCount = rollbackCount_;
    s.maxRollbackDepth = maxRollbackDepth_;
    s.desyncCount = desyncCount_;
    s.inputDelay = inputDelay_;
    s.active = active_;
    s.udpDirect = udpDirect_ || udpRelayActive_;
    s.needsResync = needsResync_;
    s.peerStalled = peerStalled_;
    return s;
}

} // namespace inutix
