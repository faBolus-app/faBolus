// The private link between faBolus on the iPhone and the watch, for both ends. PROTOCOL.md describes it.
//
// It does no input or output, keeps no clock and starts no thread: the caller hands it frames, the time
// and its own requests, one call at a time, and it answers through `fbl_io`. The callbacks must not call
// the link; such a call is refused.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The longest message, either way. A day of glucose history as JSON is about 5 KB.
#define FBL_MAX_MESSAGE 8192
// The longest this end sends. An end that only ever sends short ones can be built with less, which it then needn't have
// the memory for. It still takes any.
#ifndef FBL_MAX_SENT
#define FBL_MAX_SENT FBL_MAX_MESSAGE
#endif
// The longest frame: what the watch's Bluetooth carries in one packet.
#define FBL_MAX_FRAME 244
// The shortest frame limit a connection may have. An iPhone offers at least 182.
#define FBL_MIN_FRAME 64
#define FBL_KEY_LEN 32
#define FBL_CODE_LEN 6
#define FBL_NO_DEADLINE UINT64_MAX

typedef enum { FBL_PHONE, FBL_WATCH } fbl_role;

typedef enum {
  FBL_OK = 0,
  // Called from one of the link's own callbacks.
  FBL_REENTERED = -1,
  // There's no session with the other end.
  FBL_NO_SESSION = -2,
  // The message before this one is still going.
  FBL_BUSY = -3,
  // Empty, or longer than FBL_MAX_SENT.
  FBL_BAD_LENGTH = -4,
  // Not connected, or the code isn't six digits.
  FBL_CANNOT_PAIR = -5,
  // The random source or a cipher failed.
  FBL_CRYPTO_FAILED = -6,
} fbl_result;

typedef enum {
  // Both ends hold the key and a fresh session: messages can go.
  FBL_EVENT_SESSION_UP,
  FBL_EVENT_SESSION_DOWN,
  // The other end has taken the message sent last.
  FBL_EVENT_SENT,
  // The message sent last wasn't confirmed. The other end may have it all the same.
  FBL_EVENT_NOT_CONFIRMED,
  FBL_EVENT_PAIRED,
  // `reason` is an fbl_pair_failure.
  FBL_EVENT_PAIR_FAILED,
  // Phone only: the watch says it holds no key, or another one. Only a hint, since nothing signs it.
  FBL_EVENT_WATCH_NOT_PAIRED,
  // Phone only: the watch speaks another version of the link.
  FBL_EVENT_WATCH_OTHER_VERSION,
} fbl_event;

typedef enum {
  FBL_PAIR_WRONG_CODE = 1,
  // Nothing came from the other end in time.
  FBL_PAIR_TIMED_OUT,
  // The connection dropped.
  FBL_PAIR_DISCONNECTED,
  // The watch isn't showing a code.
  FBL_PAIR_NOT_OPEN,
  // The key couldn't be saved.
  FBL_PAIR_NOT_SAVED,
  // Something came that doesn't belong there.
  FBL_PAIR_BROKEN,
} fbl_pair_failure;

// What the link does to the world around it.
typedef struct {
  void *ctx;
  // Sends one frame. False when it can't go now: the link tries again.
  bool (*send)(void *ctx, const uint8_t *frame, size_t len);
  // Hands over a whole message, each at most once in a session. False when it can't be taken now: it isn't
  // confirmed, and the other end sends it again.
  bool (*deliver)(void *ctx, const uint8_t *message, size_t len);
  // Saves the key of a pairing, in place of any other. The pairing fails when this does.
  bool (*save_key)(void *ctx, const uint8_t key[FBL_KEY_LEN]);
  void (*event)(void *ctx, fbl_event event, int reason);
} fbl_io;

// The ciphers. Each returns false when it fails.
typedef struct {
  void *ctx;
  bool (*random)(void *ctx, uint8_t *out, size_t len);
  bool (*hmac_sha256)(void *ctx, const uint8_t *key, size_t key_len, const uint8_t *data, size_t len,
                      uint8_t out[32]);
  // AES-128-GCM. `out` gets `len` bytes and then the 16-byte tag; it may not overlap `in`.
  bool (*seal)(void *ctx, const uint8_t key[16], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len,
               const uint8_t *in, size_t len, uint8_t *out);
  // `len` counts the tag. False when the tag doesn't match.
  bool (*open)(void *ctx, const uint8_t key[16], const uint8_t nonce[12], const uint8_t *aad, size_t aad_len,
               const uint8_t *in, size_t len, uint8_t *out);
  // EC-JPAKE on P-256 with SHA-256, as Mbed TLS does it. The phone is the client. Rounds are 1 and 2.
  void *(*jpake_new)(void *ctx, fbl_role role, const uint8_t *secret, size_t len);
  bool (*jpake_write)(void *ctx, void *jpake, int round, uint8_t *out, size_t cap, size_t *len);
  bool (*jpake_read)(void *ctx, void *jpake, int round, const uint8_t *in, size_t len);
  bool (*jpake_derive)(void *ctx, void *jpake, uint8_t out[32]);
  void (*jpake_free)(void *ctx, void *jpake);
} fbl_crypto;

typedef struct fbl_link fbl_link;

// The memory a link takes. It's set up in place, since the watch has no allocator to spare.
size_t fbl_size(void);
fbl_link *fbl_init(void *memory, fbl_role role, const fbl_io *io, const fbl_crypto *crypto);

// Uses a saved key, or none (NULL), which ends any session.
fbl_result fbl_set_key(fbl_link *l, const uint8_t *key, uint64_t now);
bool fbl_has_key(const fbl_link *l);

// The Bluetooth connection is up and the other end can be reached with frames of up to `max_frame` bytes.
// Called again when only that changes.
fbl_result fbl_connected(fbl_link *l, size_t max_frame, uint64_t now);
fbl_result fbl_disconnected(fbl_link *l, uint64_t now);

// A frame from the other end, or from anything else that can reach this one.
fbl_result fbl_receive(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now);

// The transport can take frames again.
fbl_result fbl_ready(fbl_link *l, uint64_t now);

// Sends a message. FBL_OK means exactly one FBL_EVENT_SENT or FBL_EVENT_NOT_CONFIRMED follows.
fbl_result fbl_send(fbl_link *l, const uint8_t *message, size_t len, uint64_t now);
bool fbl_session_is_up(const fbl_link *l);
bool fbl_is_sending(const fbl_link *l);

// Pairs with a code of six digits. The watch makes and shows a new one each time and waits for the phone;
// the phone starts with the one the user typed. A code is good for one try.
fbl_result fbl_pair(fbl_link *l, const char code[FBL_CODE_LEN], uint64_t now);
fbl_result fbl_cancel_pairing(fbl_link *l, uint64_t now);
bool fbl_is_pairing(const fbl_link *l);
// A code from the link's random source.
fbl_result fbl_make_code(fbl_link *l, char code[FBL_CODE_LEN + 1]);

// When fbl_tick is next due, or FBL_NO_DEADLINE. Changes with every call.
uint64_t fbl_deadline(const fbl_link *l);
fbl_result fbl_tick(fbl_link *l, uint64_t now);

#ifdef __cplusplus
}
#endif
