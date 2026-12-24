#ifndef INUTIX_ROLLBACK_H
#define INUTIX_ROLLBACK_H

#include <cstdint>
#include <cstddef>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace inutix {

static constexpr int kMaxPlayers = 4;
static constexpr int kStateRingSize = 32;
static constexpr int kInputHistorySize = 512;
static constexpr int kPacketRedundancy = 12;
static constexpr int kLegacyPacketRedundancy = 8;

/// Paquete binario GGPO ultra-compacto (50 bytes) con redundancia de los últimos
/// 12 frames (~200 ms) y eco de timestamp para medir RTT/jitter real en 4G/5G.
#pragma pack(push, 1)
struct RollbackPacketV1 {
    uint16_t magic;       // 0x4958 ('IX')
    uint8_t  type;        // 1 = input, 2 = ping, 3 = pong
    uint8_t  slot;        // 0..3
    int32_t  frame;       // último frame incluido en inputs[0]
    int32_t  ackFrame;    // último frame confirmado recibido del peer
    uint32_t checksum;    // CRC32 del estado en (frame - frame%60) o 0
    uint8_t  inputCount;  // 1..8
    uint8_t  flags;       // bit0 = resync_req
    uint16_t inputs[kLegacyPacketRedundancy];
    uint32_t timestampMs;
};

struct RollbackPacket {
    uint16_t magic;       // 0x4958 ('IX')
    uint8_t  type;        // 1 = input, 2 = ping, 3 = pong
    uint8_t  slot;        // 0..3
    int32_t  frame;       // último frame incluido en inputs[0]
    int32_t  ackFrame;    // último frame confirmado recibido del peer
    uint32_t checksum;    // CRC32 del estado en (frame - frame%60) o 0
    uint8_t  inputCount;  // 1..12
    uint8_t  flags;       // bit0 = resync_req, bit1 = hasAdvantage
    uint16_t inputs[kPacketRedundancy]; // inputs[0]=frame, inputs[1]=frame-1, ...
    uint32_t timestampMs;     // reloj local del emisor (ms)
    uint32_t echoTimestampMs; // último timestampMs recibido del rival (RTT real)
    int8_t   localAdvantage;  // myLag = currentFrame - remoteNewestFrame (GGPO timesync real)
    uint8_t  reserved;
};
#pragma pack(pop)

static_assert(sizeof(RollbackPacketV1) == 38, "Legacy RollbackPacketV1 must remain 38 bytes");
static_assert(sizeof(RollbackPacket) == 52, "RollbackPacket must stay compact (52 bytes)");

struct RollbackStats {
    int32_t currentFrame = 0;
    int32_t confirmedFrame = 0;
    int32_t frameAdvantage = 0;
    int32_t pingMs = 0;
    int32_t jitterMs = 0;
    int32_t rollbackCount = 0;
    int32_t maxRollbackDepth = 0;
    int32_t desyncCount = 0;
    int32_t inputDelay = 1;
    bool    active = false;
    bool    udpDirect = false;
    bool    needsResync = false;
    bool    peerStalled = false;
};

/// Motor determinista de Rollback Netcode estilo GGPO / Fightcade / RetroArch.
///
/// - Mantiene un ring-buffer pre-asignado de 16 estados nativos (`retro_serialize`)
///   para retroceder y re-simular sin pausas de GC ni alocaciones por frame.
/// - Predice las entradas remotas manteniendo el último estado confirmado.
/// - Al recibir entradas reales que difieren de la predicción, ejecuta rollback
///   instantáneo (`loadState` + re-simulación silenciosa sin audio/video).
/// - Aplica control de ventaja de frames (GGPO pacing) y CRC32 cada 60 frames.
class RollbackEngine {
public:
    using SaveStateFn = std::function<bool(std::vector<uint8_t>& outBuf)>;
    using LoadStateFn = std::function<bool(const uint8_t* data, size_t size)>;
    using StepFrameFn = std::function<void(bool isRollback)>;
    using SendPacketFn = std::function<void(const uint8_t* data, size_t size)>;
    using RamHashFn = std::function<uint32_t()>;

    RollbackEngine();
    ~RollbackEngine();

    void start(int localSlot,
               int playerCount,
               int inputDelay,
               int maxRollback,
               int32_t initialFrame = 0);
    void stop();
    /// Actualiza dinámicamente el número de jugadores (2–4) cuando entra J3/J4 en vivo.
    void setPlayerCount(int playerCount);
    int playerCount() const;
    /// Si `frames < 0` reactiva el modo automático adaptativo para datos móviles.
    void setInputDelay(int frames);
    /// Marca que el rival se desconectó/reconectando para liberar bloqueo de frames al instante.
    void notifyPeerSilent(int slot);
    /// Solicita resincronización limpia tras volver de segundo plano o reconexión.
    void requestResync();
    /// Limpia la bandera `needsResync_` una vez que el anfitrión envía el snapshot.
    void clearNeedsResync();
    /// Pausa brevemente el reloj de frames en núcleos pesados (PS1/N64/PSP) mientras
    /// el invitado descarga y aplica el snapshot inicial, liberándose al instante al recibir su primer paquete.
    void beginSyncHold(int32_t holdFrame, uint32_t maxHoldMs = 2200);
    bool isSyncHolding() const;

    bool isActive() const;
    int localSlot() const { return localSlot_; }
    int32_t currentFrame() const { return currentFrame_; }

    /// Configura transporte UDP directo nativo + STUN RFC 5389 (NAT hole-punching).
    bool bindUdpSocket(int localPort, const std::string& peerHost, int peerPort);
    void setUdpPeers(const std::string& publicHost, int publicPort,
                     const std::string& localHost, int localPort);
    /// Configura el Relay UDP directo del servidor (`huawei-edge:41237`, 0 Cloudflare / 0 TCP HOL).
    void setUdpRelay(const std::string& relayHost, int relayPort, uint32_t roomToken);
    void sendStunProbes();
    std::string discoveredPublicEndpoint() const;
    void closeUdpSocket();
    int udpBoundPort() const { return udpBoundPort_; }

    /// Alimenta un paquete binario recibido (desde WSS Relay o UDP directo).
    void ingestRemotePacket(const uint8_t* data, size_t len, bool fromUdp = false, bool fromUdpRelay = false);

    /// Drena paquetes del socket UDP nativo (si está enlazado).
    void pollUdp();

    /// Resetea la línea temporal al aplicar un snapshot de resincronización del anfitrión.
    void resetTimelineToFrame(int32_t frame, const uint8_t* stateData, size_t stateSize);

    /// Avanza 1 frame completo del emulador con predicción + rollback si hubo misprediction.
    /// Devuelve los milisegundos extra de pacing recomendados (0..3 ms) para
    /// mantener sincronía de reloj con el rival (GGPO frame advantage).
    int stepSimulation(uint16_t localMask,
                       const SaveStateFn& saveFn,
                       const LoadStateFn& loadFn,
                       const StepFrameFn& stepFn,
                       const SendPacketFn& relaySendFn,
                       const RamHashFn& ramHashFn = nullptr);

    /// Consulta la máscara de botones determinista para un puerto en el frame actual de simulación.
    uint16_t activeInputForPort(int port) const;

    RollbackStats getStats() const;

    /// Utilidades CRC32 + compresión zlib para estados (70–85% más ligeros).
    static uint32_t crc32(const uint8_t* data, size_t len);
    static bool compressState(const uint8_t* src, size_t srcLen, std::vector<uint8_t>& out);
    static bool decompressState(const uint8_t* src, size_t srcLen, std::vector<uint8_t>& out);

private:
    struct FrameInputs {
        int32_t frame = -1;
        uint16_t masks[kMaxPlayers] = {0, 0, 0, 0};
        uint16_t predicted[kMaxPlayers] = {0, 0, 0, 0};
        bool confirmed[kMaxPlayers] = {false, false, false, false};
    };

    struct StateSlot {
        int32_t frame = -1;
        uint32_t crc = 0;
        std::vector<uint8_t> data;
    };

    static constexpr int kCrcHistorySize = 16;
    struct CrcEntry {
        int32_t frame = -1;
        uint32_t crc = 0;
    };

    uint16_t getInputFor(int32_t frame, int port) const;
    void recordLocalInput(int32_t targetFrame, uint16_t mask);
    void saveRingState(int32_t frame, const SaveStateFn& saveFn);
    int32_t findEarliestMispredictionLocked() const;
    void sendInputPacketLocked(int32_t newestFrame, const SendPacketFn& relaySendFn);
    void recordChecksumLocked(int32_t frame, uint32_t crc);
    bool lookupChecksumLocked(int32_t frame, uint32_t& outCrc) const;
    static uint32_t nowMs();

    mutable std::mutex mu_;
    bool active_ = false;
    int localSlot_ = 0;
    int playerCount_ = 2;
    int inputDelay_ = 1;
    bool autoDelay_ = true;
    int maxRollback_ = 14;
    bool heavyCore_ = false;
    int ringCap_ = kStateRingSize;
    bool syncHoldActive_ = false;
    int32_t syncHoldFrame_ = 0;
    uint32_t syncHoldStartMs_ = 0;
    uint32_t syncHoldMaxMs_ = 2200;

    int32_t currentFrame_ = 0;
    int32_t simFrame_ = 0;
    int32_t confirmedFrame_ = -1;
    int32_t lastRecordedLocalFrame_ = -1;
    int32_t windowStallTicks_ = 0;
    CrcEntry crcHistory_[kCrcHistorySize]{};
    int crcHead_ = 0;
    int32_t remoteNewestFrame_[kMaxPlayers] = {-1, -1, -1, -1};
    uint16_t lastConfirmedMask_[kMaxPlayers] = {0, 0, 0, 0};
    uint32_t lastRemoteRecvMs_[kMaxPlayers] = {0, 0, 0, 0};
    uint32_t lastRemoteTs_[kMaxPlayers] = {0, 0, 0, 0};
    int32_t remoteReportedLag_[kMaxPlayers] = {0, 0, 0, 0};
    bool remoteHasLag_[kMaxPlayers] = {false, false, false, false};
    bool slotStalled_[kMaxPlayers] = {false, false, false, false};
    int32_t remoteChecksumFrame_ = -1;
    uint32_t remoteChecksum_ = 0;
    uint32_t lastLocalChecksum_ = 0;
    int32_t lastLocalChecksumFrame_ = -1;

    int32_t pingMs_ = 0;
    int32_t jitterMs_ = 0;
    int32_t rollbackCount_ = 0;
    int32_t maxRollbackDepth_ = 0;
    int32_t desyncCount_ = 0;
    int32_t lockTicks_ = 0;
    int32_t lastRelativeAdvantage_ = 0;
    uint16_t lastSentLocalMask_ = 0;
    int32_t lastRelaySentFrame_ = -100;
    bool needsResync_ = false;
    bool peerStalled_ = false;
    uint32_t lastPingSentMs_ = 0;
    uint32_t lastAutoDelayMs_ = 0;
    uint32_t lastDelayDecreaseMs_ = 0;
    uint32_t lastResyncReqMs_ = 0;
    uint32_t sessionStartMs_ = 0;

    FrameInputs history_[kInputHistorySize];
    StateSlot stateRing_[kStateRingSize];

    // Socket UDP no bloqueante nativo + STUN RFC 5389 NAT hole-punching (P2P directo sin TCP HOL)
    int udpFd_ = -1;
    int udpBoundPort_ = 0;
    bool udpDirect_ = false;
    uint32_t lastUdpRecvMs_ = 0;
    uint32_t lastStunProbeMs_ = 0;
    uint32_t lastPunchMs_ = 0;
    std::string discoveredPubHost_;
    int discoveredPubPort_ = 0;
    std::string peerHost_;
    int peerPort_ = 0;
    std::string peerLocalHost_;
    int peerLocalPort_ = 0;
    std::string learnedPeerHost_;
    int learnedPeerPort_ = 0;

    // Direct Server UDP Relay (60B: "IXU\x01" + uint32 token + RollbackPacket, 0 Cloudflare / 0 TCP)
    std::string udpRelayIp_;
    int udpRelayPort_ = 0;
    uint32_t udpRelayToken_ = 0;
    bool udpRelayActive_ = false;
    uint32_t lastUdpRelayRecvMs_ = 0;
    uint32_t lastUdpRelayKeepaliveMs_ = 0;
    // Seguimiento UDP por slot para no descartar paquetes WS de J3/J4 si solo J2 usa UDP
    uint32_t lastSlotUdpRecvMs_[kMaxPlayers] = {0, 0, 0, 0};
};

} // namespace inutix

#endif // INUTIX_ROLLBACK_H
