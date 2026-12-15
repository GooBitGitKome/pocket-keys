/* C ABI of pocket-keys-secure-ffi (src/lib.rs): iPhone role of the PocketKeys pairing and session core.
 * Every handle returned through an out parameter must be released with its *_free function, except where a
 * function is documented as consuming it. Buffers are owned by the caller and released (and zeroized) with
 * pk_buffer_free / pk_buffer_list_free. Status codes: PK_OK or one of PK_ERR_*. */
#ifndef POCKET_KEYS_SECURE_H
#define POCKET_KEYS_SECURE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

#define PK_OK 0
#define PK_ERR_ARGUMENT 1
#define PK_ERR_RANDOM 2
#define PK_ERR_PAKE 3
#define PK_ERR_KEY_CONFIRMATION 4
#define PK_ERR_NOISE 5
#define PK_ERR_INVALID_KEY 6
#define PK_ERR_RECORD 7
#define PK_ERR_CLOSED 8

#define PK_PUBLIC_KEY_BYTES 32
#define PK_PRIVATE_KEY_BYTES 32
#define PK_TRANSACTION_ID_BYTES 16
#define PK_CPACE_TAG_BYTES 64
#define PK_RECOVERY_PROOF_BYTES 32

typedef struct PKStaticKeys PKStaticKeys;
typedef struct PKPhonePake PKPhonePake;
typedef struct PKHandshake PKHandshake;
typedef struct PKSession PKSession;
typedef struct PKChunkAssembler PKChunkAssembler;

/* ptr is NULL exactly when len is 0. */
typedef struct { uint8_t *_Nullable ptr; size_t len; } PKBuffer;
typedef struct { PKBuffer *_Nullable items; size_t count; } PKBufferList;

void pk_buffer_free(PKBuffer buffer);
void pk_buffer_list_free(PKBufferList list);

/* Long-term X25519 identity. */
int32_t pk_static_keys_generate(PKStaticKeys *_Nullable *_Nonnull out);
int32_t pk_static_keys_restore(const uint8_t *_Nullable private_key, size_t private_key_len, PKStaticKeys *_Nullable *_Nonnull out);
int32_t pk_static_keys_public_key(const PKStaticKeys *keys, uint8_t *out /* 32 bytes */);
/* For Keychain persistence only; the caller must wipe its copy. */
int32_t pk_static_keys_private_key(const PKStaticKeys *keys, uint8_t *out /* 32 bytes */);
void pk_static_keys_free(PKStaticKeys *_Nullable keys);

/* CPace responder: pin is exactly 6 ASCII digits; pc_message comes from pair_start. */
int32_t pk_phone_pake_respond(const uint8_t *_Nullable pin, size_t pin_len,
                              const uint8_t *_Nullable pc_message, size_t pc_message_len,
                              PKPhonePake *_Nullable *_Nonnull out_state, PKBuffer *out_message,
                              uint8_t *out_tag /* 64 bytes */);
int32_t pk_phone_pake_transaction(const PKPhonePake *state, uint8_t *out /* 16 bytes */);
/* Consumes state. On success returns the XXpsk0 registration handshake (responder) for keys. */
int32_t pk_phone_pake_confirm(PKPhonePake *state, const uint8_t *_Nullable pc_tag, size_t pc_tag_len,
                              const PKStaticKeys *keys, PKHandshake *_Nullable *_Nonnull out_handshake);
void pk_phone_pake_free(PKPhonePake *_Nullable state);

/* Noise KK responder for session_start, bound to the registered PC public key. */
int32_t pk_handshake_session_accept(const PKStaticKeys *keys, const uint8_t *_Nullable peer_public_key,
                                    size_t peer_public_key_len, PKHandshake *_Nullable *_Nonnull out);
/* Any read/write failure closes the handshake; later calls return PK_ERR_CLOSED. */
int32_t pk_handshake_read(PKHandshake *handshake, const uint8_t *_Nullable message, size_t message_len);
int32_t pk_handshake_write(PKHandshake *handshake, PKBuffer *out);
bool pk_handshake_is_finished(const PKHandshake *handshake);
/* Registration only: after the handshake finished and before pk_handshake_finish. transaction is 16 bytes. */
int32_t pk_handshake_recovery_proof(const PKHandshake *handshake, const uint8_t *_Nullable transaction,
                                    size_t transaction_len, uint8_t *out /* 32 bytes */);
/* Consumes handshake. Writes the authenticated PC static key. */
int32_t pk_handshake_finish(PKHandshake *handshake, uint8_t *out_peer_public_key /* 32 bytes */,
                            PKSession *_Nullable *_Nonnull out_session);
void pk_handshake_free(PKHandshake *_Nullable handshake);

/* Noise transport. Any error closes the session permanently. */
int32_t pk_session_seal(PKSession *session, const uint8_t *_Nullable message, size_t message_len, PKBufferList *out_records);
/* out_message stays empty until the final record of a message has been opened. */
int32_t pk_session_open(PKSession *session, const uint8_t *_Nullable record, size_t record_len, PKBuffer *out_message);
bool pk_session_is_closed(const PKSession *session);
void pk_session_free(PKSession *_Nullable session);

/* E2 BLE framing: counter increments per record and per direction, starting at 0 on each connection. */
int32_t pk_chunk_record(uint16_t counter, const uint8_t *_Nullable record, size_t record_len, size_t max_frame,
                        PKBufferList *out_frames);
PKChunkAssembler *pk_chunk_assembler_new(void);
/* out_record stays empty until a record is complete. */
int32_t pk_chunk_assembler_add(PKChunkAssembler *assembler, const uint8_t *_Nullable frame, size_t frame_len, PKBuffer *out_record);
void pk_chunk_assembler_free(PKChunkAssembler *_Nullable assembler);

#pragma clang assume_nonnull end

#endif
