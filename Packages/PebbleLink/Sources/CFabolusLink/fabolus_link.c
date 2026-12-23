#include "include/fabolus_link.h"

#include <string.h>

// The frames, by their first byte. PROTOCOL.md has the layouts.
enum {
  FRAME_PAIR = 0x01,
  FRAME_HELLO = 0x10,
  FRAME_REPLY = 0x11,
  FRAME_REFUSED = 0x12,
  FRAME_SEALED = 0x20,
};

// Why the watch refuses. Unsigned, so only ever a hint.
enum { REFUSED_NOT_PAIRED = 1, REFUSED_VERSION, REFUSED_NO_SESSION, REFUSED_PAIRING_CLOSED, REFUSED_PAIRING };

// What a sealed frame carries, by its first byte.
enum { SEALED_PART = 1, SEALED_ACK, SEALED_OPEN };

enum {
  VERSION = 1,
  HASH = 32,
  MAC = 16,
  NONCE = 16,
  KEY_ID = 8,
  TAG = 16,
  HELLO_LEN = 1 + 1 + KEY_ID + NONCE + MAC,
  REPLY_LEN = 1 + 1 + NONCE + MAC,
  SEALED_HEAD = 1 + 4,
  PART_HEAD = 1 + 4 + 2 + 2,
  ACK_LEN = 1 + 4,
  PAIR_HEAD = 1 + 1 + 2 + 2,
  // Round one is at most 330 bytes.
  PAIR_MAX = 400,
};

enum {
  // From a message's last part to sending it all again, and how often it goes in all. A phone whose app
  // was suspended needs a few seconds to wake.
  RESEND_MS = 3000,
  SENDS = 4,
  HELLO_FIRST_MS = 2000,
  HELLO_LAST_MS = 60000,
  BLOCKED_MS = 100,
  REFUSE_EVERY_MS = 1000,
  // How long the watch shows a code, and how long the phone waits for one to be accepted.
  WATCH_PAIRING_MS = 120000,
  PHONE_PAIRING_MS = 30000,
};

typedef struct {
  bool valid;
  uint8_t key_out[16];
  uint8_t key_in[16];
  // Counters start at 1 and only go up; each is a nonce, used once.
  uint32_t last_out;
  uint32_t last_in;
} session;

struct fbl_link {
  fbl_role role;
  fbl_io io;
  fbl_crypto crypto;
  bool inside;
  bool connected;
  size_t max_frame;

  bool has_key;
  uint8_t key[FBL_KEY_LEN];

  session active;
  // Phone: the watch has shown that it holds `active` too. Watch: always true with a session.
  bool confirmed;
  // Watch: the session a hello offers. It replaces `active` once a frame proves that the phone holds it,
  // so nobody can end a session just by saying hello.
  session offered;

  // Phone: the hello that's out.
  bool hello_waiting;
  uint8_t hello_nonce[NONCE];
  uint32_t hello_wait_ms;
  uint64_t hello_at;
  // Phone: when the opening frame goes again, and how often it has gone.
  bool open_pending;
  uint8_t open_sends;
  uint64_t open_at;

  // One unsealed frame waiting to go; a newer one replaces it.
  uint8_t control[HELLO_LEN];
  size_t control_len;
  // What the watch refused last, 0 for nothing yet, so that a flood gets one answer a second.
  uint8_t refused;
  uint64_t refused_at;

  bool ack_pending;
  uint32_t ack_id;

  bool sending;
  uint8_t tx[FBL_MAX_MESSAGE];
  size_t tx_len;
  size_t tx_offset;
  uint32_t tx_id;
  uint8_t tx_sends;
  uint64_t tx_at;

  uint8_t rx[FBL_MAX_MESSAGE];
  uint32_t rx_id;
  size_t rx_len;
  size_t rx_total;
  uint32_t rx_done_id;

  bool blocked;
  uint64_t blocked_until;

  // Pairing. `step` is the message expected next.
  bool pairing;
  uint8_t pair_step;
  void *jpake;
  uint8_t transcript[HASH];
  uint8_t confirm_key[HASH];
  uint8_t new_key[FBL_KEY_LEN];
  uint64_t pair_until;
  uint8_t pair_in[PAIR_MAX];
  size_t pair_in_len;
  size_t pair_in_total;
  uint8_t pair_out[PAIR_MAX];
  size_t pair_out_len;
  size_t pair_out_offset;
  uint8_t pair_out_step;
};

// MARK: small things

static void wipe(void *p, size_t len) {
  volatile uint8_t *b = p;
  while (len--) *b++ = 0;
}

static bool same(const uint8_t *a, const uint8_t *b, size_t len) {
  uint8_t diff = 0;
  for (size_t i = 0; i < len; i++) diff |= a[i] ^ b[i];
  return diff == 0;
}

static void put16(uint8_t *p, size_t v) {
  p[0] = (uint8_t)(v >> 8);
  p[1] = (uint8_t)v;
}

static void put32(uint8_t *p, uint32_t v) {
  put16(p, v >> 16);
  put16(p + 2, v & 0xFFFF);
}

static size_t get16(const uint8_t *p) { return ((size_t)p[0] << 8) | p[1]; }

static uint32_t get32(const uint8_t *p) { return ((uint32_t)get16(p) << 16) | (uint32_t)get16(p + 2); }

static void tell(fbl_link *l, fbl_event event, int reason) { l->io.event(l->io.ctx, event, reason); }

// HMAC over a label and up to two more pieces.
static bool mac(fbl_link *l, const uint8_t key[HASH], const char *label, const uint8_t *a, size_t a_len,
                const uint8_t *b, size_t b_len, uint8_t out[HASH]) {
  uint8_t data[96];
  const size_t label_len = strlen(label);
  if (label_len + a_len + b_len > sizeof(data)) return false;
  memcpy(data, label, label_len);
  if (a_len) memcpy(data + label_len, a, a_len);
  if (b_len) memcpy(data + label_len + a_len, b, b_len);
  return l->crypto.hmac_sha256(l->crypto.ctx, key, HASH, data, label_len + a_len + b_len, out);
}

// MARK: sessions

static void end_sending(fbl_link *l, bool taken) {
  if (!l->sending) return;
  l->sending = false;
  l->tx_len = 0;
  tell(l, taken ? FBL_EVENT_SENT : FBL_EVENT_NOT_CONFIRMED, 0);
}

static void clear_session_state(fbl_link *l) {
  l->ack_pending = false;
  l->open_pending = false;
  l->rx_id = 0;
  l->rx_len = 0;
  l->rx_total = 0;
  l->rx_done_id = 0;
  l->tx_id = 0;
}

static void drop_session(fbl_link *l) {
  const bool was_up = l->active.valid && l->confirmed;
  wipe(&l->active, sizeof(l->active));
  l->confirmed = false;
  clear_session_state(l);
  end_sending(l, false);
  if (was_up) tell(l, FBL_EVENT_SESSION_DOWN, 0);
}

static bool make_session(fbl_link *l, const uint8_t phone_nonce[NONCE], const uint8_t watch_nonce[NONCE],
                         session *s) {
  uint8_t root[HASH], to_watch[HASH], to_phone[HASH];
  const bool made = mac(l, l->key, "session", phone_nonce, NONCE, watch_nonce, NONCE, root) &&
                    mac(l, root, "phone to watch", NULL, 0, NULL, 0, to_watch) &&
                    mac(l, root, "watch to phone", NULL, 0, NULL, 0, to_phone);
  if (made) {
    const bool phone = l->role == FBL_PHONE;
    memset(s, 0, sizeof(*s));
    memcpy(s->key_out, phone ? to_watch : to_phone, sizeof(s->key_out));
    memcpy(s->key_in, phone ? to_phone : to_watch, sizeof(s->key_in));
    s->valid = true;
  }
  wipe(root, sizeof(root));
  wipe(to_watch, sizeof(to_watch));
  wipe(to_phone, sizeof(to_phone));
  return made;
}

static bool key_id(fbl_link *l, uint8_t out[KEY_ID]) {
  uint8_t full[HASH];
  if (!mac(l, l->key, "id", NULL, 0, NULL, 0, full)) return false;
  memcpy(out, full, KEY_ID);
  return true;
}

static bool hello_mac(fbl_link *l, const uint8_t *hello, uint8_t out[HASH]) {
  return mac(l, l->key, "hello", hello, HELLO_LEN - MAC, NULL, 0, out);
}

static bool reply_mac(fbl_link *l, const uint8_t *reply, const uint8_t phone_nonce[NONCE], uint8_t out[HASH]) {
  return mac(l, l->key, "reply", reply, REPLY_LEN - MAC, phone_nonce, NONCE, out);
}

static void say_hello(fbl_link *l, uint64_t now) {
  uint8_t full[HASH];
  uint8_t *h = l->control;
  l->control_len = 0;
  l->hello_waiting = false;
  l->hello_at = now + l->hello_wait_ms;
  l->hello_wait_ms = l->hello_wait_ms * 2 > HELLO_LAST_MS ? HELLO_LAST_MS : l->hello_wait_ms * 2;
  if (!l->crypto.random(l->crypto.ctx, l->hello_nonce, NONCE)) return;
  h[0] = FRAME_HELLO;
  h[1] = VERSION;
  if (!key_id(l, h + 2)) return;
  memcpy(h + 2 + KEY_ID, l->hello_nonce, NONCE);
  if (!hello_mac(l, h, full)) return;
  memcpy(h + HELLO_LEN - MAC, full, MAC);
  l->control_len = HELLO_LEN;
  l->hello_waiting = true;
}

static void start_hello(fbl_link *l, uint64_t now) {
  if (l->role != FBL_PHONE || !l->has_key || !l->connected || l->pairing) return;
  l->hello_wait_ms = HELLO_FIRST_MS;
  say_hello(l, now);
}

static void refuse(fbl_link *l, uint8_t reason, uint64_t now) {
  if (l->refused == reason && now < l->refused_at + REFUSE_EVERY_MS) return;
  l->refused = reason;
  l->refused_at = now;
  l->control[0] = FRAME_REFUSED;
  l->control[1] = reason;
  l->control_len = 2;
}

// MARK: pairing

static void end_pairing(fbl_link *l) {
  l->pairing = false;
  if (l->jpake) l->crypto.jpake_free(l->crypto.ctx, l->jpake);
  l->jpake = NULL;
  l->pair_out_len = 0;
  l->pair_out_offset = 0;
  l->pair_in_len = 0;
  l->pair_in_total = 0;
  wipe(l->transcript, sizeof(l->transcript));
  wipe(l->confirm_key, sizeof(l->confirm_key));
  wipe(l->new_key, sizeof(l->new_key));
}

static void fail_pairing(fbl_link *l, fbl_pair_failure why, uint64_t now) {
  if (!l->pairing) return;
  end_pairing(l);
  tell(l, FBL_EVENT_PAIR_FAILED, (int)why);
  start_hello(l, now);
}

// The watch also says so, since the code is spent.
static void refuse_pairing(fbl_link *l, fbl_pair_failure why, uint64_t now) {
  if (l->role == FBL_WATCH) {
    l->refused = 0;
    refuse(l, REFUSED_PAIRING, now);
  }
  fail_pairing(l, why, now);
}

static bool add_to_transcript(fbl_link *l, const uint8_t *data, size_t len) {
  uint8_t next[HASH];
  if (!l->crypto.hmac_sha256(l->crypto.ctx, l->transcript, HASH, data, len, next)) return false;
  memcpy(l->transcript, next, HASH);
  return true;
}

static bool pair_mac(fbl_link *l, fbl_role from, uint8_t out[HASH]) {
  return mac(l, l->confirm_key, from == FBL_PHONE ? "phone" : "watch", l->transcript, HASH, NULL, 0, out);
}

static bool derive_keys(fbl_link *l) {
  static const char salt[HASH] = "faBolus Pebble link 1";
  uint8_t shared[HASH], root[HASH];
  const bool made =
      l->crypto.jpake_derive(l->crypto.ctx, l->jpake, shared) &&
      l->crypto.hmac_sha256(l->crypto.ctx, (const uint8_t *)salt, HASH, shared, HASH, root) &&
      mac(l, root, "confirm", NULL, 0, NULL, 0, l->confirm_key) &&
      mac(l, root, "link", NULL, 0, NULL, 0, l->new_key);
  wipe(shared, sizeof(shared));
  wipe(root, sizeof(root));
  return made;
}

// Queues pairing message `step`, which `pair_out` holds, and waits for the one after it.
static void send_pairing(fbl_link *l, uint8_t step, size_t len) {
  l->pair_out_step = step;
  l->pair_out_len = len;
  l->pair_out_offset = 0;
  l->pair_step = step + 1;
}

static bool send_round(fbl_link *l, uint8_t step, int round) {
  size_t len = 0;
  if (!l->crypto.jpake_write(l->crypto.ctx, l->jpake, round, l->pair_out, PAIR_MAX, &len) || len == 0 ||
      len > PAIR_MAX || !add_to_transcript(l, l->pair_out, len)) {
    return false;
  }
  send_pairing(l, step, len);
  return true;
}

static bool read_round(fbl_link *l, int round) {
  return l->crypto.jpake_read(l->crypto.ctx, l->jpake, round, l->pair_in, l->pair_in_len) &&
         add_to_transcript(l, l->pair_in, l->pair_in_len);
}

static bool send_proof(fbl_link *l, uint8_t step) {
  if (!pair_mac(l, l->role, l->pair_out)) return false;
  send_pairing(l, step, HASH);
  return true;
}

static bool proof_is_right(fbl_link *l) {
  uint8_t want[HASH];
  const fbl_role other = l->role == FBL_PHONE ? FBL_WATCH : FBL_PHONE;
  return l->pair_in_len == HASH && pair_mac(l, other, want) && same(want, l->pair_in, HASH);
}

static void use_key(fbl_link *l, const uint8_t key[FBL_KEY_LEN]) {
  drop_session(l);
  wipe(&l->offered, sizeof(l->offered));
  l->hello_waiting = false;
  if (l->control_len == HELLO_LEN) l->control_len = 0;
  l->has_key = key != NULL;
  if (key) {
    memcpy(l->key, key, FBL_KEY_LEN);
  } else {
    wipe(l->key, FBL_KEY_LEN);
  }
}

// Saves the new key and uses it. The watch's proof still has to go, so only its secrets are dropped.
static bool adopt_new_key(fbl_link *l) {
  if (!l->io.save_key(l->io.ctx, l->new_key)) return false;
  use_key(l, l->new_key);
  return true;
}

// A whole pairing message has come. The phone sends the odd steps and the watch the even ones.
static void handle_pairing(fbl_link *l, uint64_t now) {
  bool ok = false;
  switch (l->pair_step) {
    case 1:
      ok = read_round(l, 1) && send_round(l, 2, 1);
      break;
    case 2:
      ok = read_round(l, 1) && send_round(l, 3, 2);
      break;
    case 3:
      ok = read_round(l, 2) && send_round(l, 4, 2) && derive_keys(l);
      break;
    case 4:
      ok = read_round(l, 2) && derive_keys(l) && send_proof(l, 5);
      break;
    case 5:
    case 6:
      if (!proof_is_right(l)) {
        refuse_pairing(l, FBL_PAIR_WRONG_CODE, now);
        return;
      }
      if (l->role == FBL_WATCH && !send_proof(l, 6)) break;
      if (!adopt_new_key(l)) {
        refuse_pairing(l, FBL_PAIR_NOT_SAVED, now);
        return;
      }
      // The watch's last message is still queued: it goes before anything else (`pump`).
      {
        const size_t left = l->pair_out_len;
        end_pairing(l);
        if (l->role == FBL_WATCH) l->pair_out_len = left;
      }
      tell(l, FBL_EVENT_PAIRED, 0);
      start_hello(l, now);
      return;
    default:
      break;
  }
  l->pair_in_len = 0;
  l->pair_in_total = 0;
  if (!ok) refuse_pairing(l, FBL_PAIR_BROKEN, now);
}

static void receive_pairing(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now) {
  if (!l->pairing) {
    if (l->role == FBL_WATCH) refuse(l, REFUSED_PAIRING_CLOSED, now);
    return;
  }
  if (len <= PAIR_HEAD) return;
  const uint8_t step = frame[1];
  const size_t offset = get16(frame + 2), total = get16(frame + 4), n = len - PAIR_HEAD;
  // Bluetooth keeps the order and a code is good for one try, so whatever doesn't fit ends it.
  if (step != l->pair_step || l->pair_out_len != 0 || total > PAIR_MAX || offset != l->pair_in_len ||
      offset + n > total || (offset != 0 && total != l->pair_in_total)) {
    refuse_pairing(l, FBL_PAIR_BROKEN, now);
    return;
  }
  memcpy(l->pair_in + offset, frame + PAIR_HEAD, n);
  l->pair_in_len = offset + n;
  l->pair_in_total = total;
  if (l->pair_in_len == total) handle_pairing(l, now);
}

// MARK: the watch's side of a session

static void receive_hello(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now) {
  uint8_t id[KEY_ID], full[HASH], nonce[NONCE];
  if (l->role != FBL_WATCH || len < 2) return;
  if (frame[1] != VERSION) {
    refuse(l, REFUSED_VERSION, now);
    return;
  }
  if (len != HELLO_LEN) return;
  if (!l->has_key || !key_id(l, id) || !same(id, frame + 2, KEY_ID)) {
    refuse(l, REFUSED_NOT_PAIRED, now);
    return;
  }
  if (!hello_mac(l, frame, full) || !same(full, frame + HELLO_LEN - MAC, MAC)) return;
  if (!l->crypto.random(l->crypto.ctx, nonce, NONCE)) return;
  if (!make_session(l, frame + 2 + KEY_ID, nonce, &l->offered)) return;
  uint8_t *r = l->control;
  r[0] = FRAME_REPLY;
  r[1] = VERSION;
  memcpy(r + 2, nonce, NONCE);
  l->control_len = 0;
  if (!reply_mac(l, r, frame + 2 + KEY_ID, full)) return;
  memcpy(r + REPLY_LEN - MAC, full, MAC);
  l->control_len = REPLY_LEN;
}

// MARK: the phone's side of a session

static void receive_reply(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now) {
  uint8_t full[HASH];
  if (l->role != FBL_PHONE || !l->hello_waiting || len != REPLY_LEN || frame[1] != VERSION) return;
  if (!reply_mac(l, frame, l->hello_nonce, full) || !same(full, frame + REPLY_LEN - MAC, MAC)) return;
  drop_session(l);
  l->hello_waiting = false;
  if (!make_session(l, l->hello_nonce, frame + 2, &l->active)) return;
  l->open_pending = true;
  l->open_sends = 0;
  l->open_at = now;
}

static void receive_refused(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now) {
  if (l->role != FBL_PHONE || len != 2) return;
  switch (frame[1]) {
    case REFUSED_NOT_PAIRED:
    case REFUSED_VERSION:
      if (!l->hello_waiting) return;
      l->hello_waiting = false;
      l->hello_wait_ms = HELLO_LAST_MS;
      l->hello_at = now + HELLO_LAST_MS;
      tell(l, frame[1] == REFUSED_VERSION ? FBL_EVENT_WATCH_OTHER_VERSION : FBL_EVENT_WATCH_NOT_PAIRED, 0);
      break;
    case REFUSED_NO_SESSION:
      // The session stays until a new one takes its place, in case this isn't true.
      if (l->active.valid && !l->hello_waiting) start_hello(l, now);
      break;
    case REFUSED_PAIRING_CLOSED:
      fail_pairing(l, FBL_PAIR_NOT_OPEN, now);
      break;
    case REFUSED_PAIRING:
      fail_pairing(l, l->pair_step == 6 ? FBL_PAIR_WRONG_CODE : FBL_PAIR_BROKEN, now);
      break;
    default:
      break;
  }
}

// MARK: sealed frames

static void make_nonce(uint32_t counter, uint8_t nonce[12]) {
  memset(nonce, 0, 12);
  put32(nonce + 8, counter);
}

static bool open_with(fbl_link *l, session *s, const uint8_t *frame, size_t len, uint8_t *out) {
  uint8_t nonce[12];
  if (!s->valid) return false;
  const uint32_t counter = get32(frame + 1);
  // Seen, or overtaken by a later one.
  if (counter <= s->last_in) return false;
  make_nonce(counter, nonce);
  if (!l->crypto.open(l->crypto.ctx, s->key_in, nonce, frame, SEALED_HEAD, frame + SEALED_HEAD,
                      len - SEALED_HEAD, out)) {
    return false;
  }
  s->last_in = counter;
  return true;
}

// False when it can't go now. Its counter is spent either way.
static bool send_sealed(fbl_link *l, const uint8_t *plain, size_t len) {
  uint8_t frame[FBL_MAX_FRAME], nonce[12];
  session *s = &l->active;
  if (s->last_out == UINT32_MAX) return false;
  s->last_out++;
  frame[0] = FRAME_SEALED;
  put32(frame + 1, s->last_out);
  make_nonce(s->last_out, nonce);
  if (!l->crypto.seal(l->crypto.ctx, s->key_out, nonce, frame, SEALED_HEAD, plain, len, frame + SEALED_HEAD)) {
    return false;
  }
  return l->io.send(l->io.ctx, frame, SEALED_HEAD + len + TAG);
}

static void acknowledge(fbl_link *l, uint32_t id) {
  l->ack_pending = true;
  l->ack_id = id;
}

static void receive_part(fbl_link *l, const uint8_t *p, size_t len) {
  if (len <= PART_HEAD) return;
  const uint32_t id = get32(p + 1);
  const size_t offset = get16(p + 5), total = get16(p + 7), n = len - PART_HEAD;
  if (id <= l->rx_done_id) {
    // The confirmation was lost. Once per repeat is enough.
    if (offset + n == total) acknowledge(l, l->rx_done_id);
    return;
  }
  if (total > FBL_MAX_MESSAGE || offset + n > total) return;
  if (offset == 0) {
    l->rx_id = id;
    l->rx_total = total;
    l->rx_len = 0;
  }
  // A part went missing: the other end sends the message again from the start.
  if (id != l->rx_id || total != l->rx_total || offset != l->rx_len) return;
  memcpy(l->rx + offset, p + PART_HEAD, n);
  l->rx_len += n;
  if (l->rx_len < total) return;
  l->rx_len = 0;
  l->rx_id = 0;
  if (!l->io.deliver(l->io.ctx, l->rx, total)) return;
  l->rx_done_id = id;
  acknowledge(l, id);
}

static void receive_sealed(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now) {
  uint8_t plain[FBL_MAX_FRAME];
  if (len <= SEALED_HEAD + TAG) return;
  if (!l->active.valid && !l->offered.valid) {
    if (l->role == FBL_WATCH && l->has_key) refuse(l, REFUSED_NO_SESSION, now);
    return;
  }
  if (!open_with(l, &l->active, frame, len, plain)) {
    if (!open_with(l, &l->offered, frame, len, plain)) return;
    drop_session(l);
    l->active = l->offered;
    wipe(&l->offered, sizeof(l->offered));
  }
  const size_t n = len - SEALED_HEAD - TAG;
  if (!l->confirmed) {
    l->confirmed = true;
    l->open_pending = false;
    l->hello_wait_ms = HELLO_FIRST_MS;
    tell(l, FBL_EVENT_SESSION_UP, 0);
  }
  switch (plain[0]) {
    case SEALED_PART:
      receive_part(l, plain, n);
      break;
    case SEALED_ACK:
      if (n == ACK_LEN && l->sending && get32(plain + 1) == l->tx_id) end_sending(l, true);
      break;
    case SEALED_OPEN:
      // Any sealed frame answers it; a confirmation of nothing new does.
      if (!l->ack_pending) acknowledge(l, l->rx_done_id);
      break;
    default:
      break;
  }
}

// MARK: sending

static void block(fbl_link *l, uint64_t now) {
  l->blocked = true;
  l->blocked_until = now + BLOCKED_MS;
}

// Sends what's waiting, most urgent first, until nothing is left or the transport is full.
static void pump(fbl_link *l, uint64_t now) {
  uint8_t out[FBL_MAX_FRAME];
  l->blocked = false;
  while (l->connected) {
    if (l->pair_out_len) {
      size_t n = l->pair_out_len - l->pair_out_offset;
      if (n > l->max_frame - PAIR_HEAD) n = l->max_frame - PAIR_HEAD;
      out[0] = FRAME_PAIR;
      out[1] = l->pair_out_step;
      put16(out + 2, l->pair_out_offset);
      put16(out + 4, l->pair_out_len);
      memcpy(out + PAIR_HEAD, l->pair_out + l->pair_out_offset, n);
      if (!l->io.send(l->io.ctx, out, PAIR_HEAD + n)) return block(l, now);
      l->pair_out_offset += n;
      if (l->pair_out_offset == l->pair_out_len) l->pair_out_len = 0;
    } else if (l->control_len) {
      if (!l->io.send(l->io.ctx, l->control, l->control_len)) return block(l, now);
      l->control_len = 0;
    } else if (!l->active.valid) {
      return;
    } else if (l->open_pending && now >= l->open_at && l->open_sends < SENDS) {
      out[0] = SEALED_OPEN;
      if (!send_sealed(l, out, 1)) return block(l, now);
      l->open_sends++;
      l->open_at = now + HELLO_FIRST_MS;
    } else if (l->ack_pending) {
      out[0] = SEALED_ACK;
      put32(out + 1, l->ack_id);
      if (!send_sealed(l, out, ACK_LEN)) return block(l, now);
      l->ack_pending = false;
    } else if (l->sending && l->tx_offset < l->tx_len) {
      const size_t room = l->max_frame - SEALED_HEAD - TAG - PART_HEAD;
      size_t n = l->tx_len - l->tx_offset;
      if (n > room) n = room;
      out[0] = SEALED_PART;
      put32(out + 1, l->tx_id);
      put16(out + 5, l->tx_offset);
      put16(out + 7, l->tx_len);
      memcpy(out + PART_HEAD, l->tx + l->tx_offset, n);
      if (!send_sealed(l, out, PART_HEAD + n)) return block(l, now);
      l->tx_offset += n;
      if (l->tx_offset == l->tx_len) l->tx_at = now + RESEND_MS;
    } else {
      return;
    }
  }
}

// The session is no use any more: both ends start a new one.
static void give_up_session(fbl_link *l, uint64_t now) {
  drop_session(l);
  if (l->role == FBL_PHONE) {
    start_hello(l, now);
  } else {
    l->refused = 0;
    refuse(l, REFUSED_NO_SESSION, now);
  }
}

static void run_timers(fbl_link *l, uint64_t now) {
  if (l->pairing && now >= l->pair_until) fail_pairing(l, FBL_PAIR_TIMED_OUT, now);
  if (!l->connected) return;
  if (l->active.valid && l->active.last_out == UINT32_MAX) give_up_session(l, now);
  if (l->open_pending && now >= l->open_at && l->open_sends == SENDS) give_up_session(l, now);
  if (l->sending && l->tx_offset == l->tx_len && now >= l->tx_at) {
    if (l->tx_sends == SENDS) {
      give_up_session(l, now);
    } else {
      l->tx_sends++;
      l->tx_offset = 0;
    }
  }
  if (l->role == FBL_PHONE && l->has_key && !l->pairing && now >= l->hello_at &&
      (l->hello_waiting || !l->active.valid)) {
    say_hello(l, now);
  }
}

// MARK: the interface

// Every entry goes through these two, so timers and sending can't be forgotten.
static bool enter(fbl_link *l) {
  if (l->inside) return false;
  l->inside = true;
  return true;
}

static fbl_result leave(fbl_link *l, uint64_t now, fbl_result result) {
  run_timers(l, now);
  if (!l->blocked || now >= l->blocked_until) pump(l, now);
  l->inside = false;
  return result;
}

size_t fbl_size(void) { return sizeof(fbl_link); }

fbl_link *fbl_init(void *memory, fbl_role role, const fbl_io *io, const fbl_crypto *crypto) {
  fbl_link *l = memory;
  memset(l, 0, sizeof(*l));
  l->role = role;
  l->io = *io;
  l->crypto = *crypto;
  return l;
}

fbl_result fbl_set_key(fbl_link *l, const uint8_t *key, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  use_key(l, key);
  start_hello(l, now);
  return leave(l, now, FBL_OK);
}

bool fbl_has_key(const fbl_link *l) { return l->has_key; }

fbl_result fbl_connected(fbl_link *l, size_t max_frame, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  if (max_frame < FBL_MIN_FRAME) return leave(l, now, FBL_BAD_LENGTH);
  l->max_frame = max_frame > FBL_MAX_FRAME ? FBL_MAX_FRAME : max_frame;
  if (!l->connected) {
    l->connected = true;
    l->control_len = 0;
    l->refused = 0;
    start_hello(l, now);
  }
  return leave(l, now, FBL_OK);
}

fbl_result fbl_disconnected(fbl_link *l, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  if (l->connected) {
    l->connected = false;
    l->control_len = 0;
    l->pair_out_len = 0;
    l->hello_waiting = false;
    wipe(&l->offered, sizeof(l->offered));
    drop_session(l);
    // A code that no phone has tried yet stays up while the phone reconnects.
    if (l->role == FBL_PHONE || l->pair_step != 1 || l->pair_in_len) {
      fail_pairing(l, FBL_PAIR_DISCONNECTED, now);
    }
  }
  return leave(l, now, FBL_OK);
}

fbl_result fbl_receive(fbl_link *l, const uint8_t *frame, size_t len, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  if (l->connected && len > 0 && len <= FBL_MAX_FRAME) {
    switch (frame[0]) {
      case FRAME_PAIR:
        receive_pairing(l, frame, len, now);
        break;
      case FRAME_HELLO:
        receive_hello(l, frame, len, now);
        break;
      case FRAME_REPLY:
        receive_reply(l, frame, len, now);
        break;
      case FRAME_REFUSED:
        receive_refused(l, frame, len, now);
        break;
      case FRAME_SEALED:
        receive_sealed(l, frame, len, now);
        break;
      default:
        break;
    }
  }
  return leave(l, now, FBL_OK);
}

fbl_result fbl_ready(fbl_link *l, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  l->blocked = false;
  return leave(l, now, FBL_OK);
}

bool fbl_session_is_up(const fbl_link *l) { return l->active.valid && l->confirmed; }

bool fbl_is_sending(const fbl_link *l) { return l->sending; }

fbl_result fbl_send(fbl_link *l, const uint8_t *message, size_t len, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  if (!fbl_session_is_up(l)) {
    // Only the phone can start a session, and it may think there is one.
    if (l->role == FBL_WATCH && l->connected && l->has_key) refuse(l, REFUSED_NO_SESSION, now);
    return leave(l, now, FBL_NO_SESSION);
  }
  if (l->sending) return leave(l, now, FBL_BUSY);
  if (len == 0 || len > FBL_MAX_MESSAGE) return leave(l, now, FBL_BAD_LENGTH);
  memcpy(l->tx, message, len);
  l->tx_len = len;
  l->tx_offset = 0;
  l->tx_id++;
  l->tx_sends = 1;
  l->sending = true;
  return leave(l, now, FBL_OK);
}

fbl_result fbl_pair(fbl_link *l, const char code[FBL_CODE_LEN], uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  for (int i = 0; i < FBL_CODE_LEN; i++) {
    if (code[i] < '0' || code[i] > '9') return leave(l, now, FBL_CANNOT_PAIR);
  }
  if (l->role == FBL_PHONE && !l->connected) return leave(l, now, FBL_CANNOT_PAIR);
  end_pairing(l);
  l->hello_waiting = false;
  l->jpake = l->crypto.jpake_new(l->crypto.ctx, l->role, (const uint8_t *)code, FBL_CODE_LEN);
  if (!l->jpake) return leave(l, now, FBL_CRYPTO_FAILED);
  l->pairing = true;
  l->pair_step = 1;
  l->pair_until = now + (l->role == FBL_WATCH ? WATCH_PAIRING_MS : PHONE_PAIRING_MS);
  if (l->role == FBL_PHONE && !send_round(l, 1, 1)) {
    end_pairing(l);
    return leave(l, now, FBL_CRYPTO_FAILED);
  }
  return leave(l, now, FBL_OK);
}

fbl_result fbl_cancel_pairing(fbl_link *l, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  if (l->pairing) {
    end_pairing(l);
    start_hello(l, now);
  }
  return leave(l, now, FBL_OK);
}

bool fbl_is_pairing(const fbl_link *l) { return l->pairing; }

fbl_result fbl_make_code(fbl_link *l, char code[FBL_CODE_LEN + 1]) {
  uint32_t v;
  // Above the last whole million, low codes would come up more often.
  do {
    uint8_t b[4];
    if (!l->crypto.random(l->crypto.ctx, b, sizeof(b))) return FBL_CRYPTO_FAILED;
    v = get32(b);
  } while (v >= 4294000000u);
  v %= 1000000u;
  for (int i = FBL_CODE_LEN - 1; i >= 0; i--) {
    code[i] = (char)('0' + v % 10);
    v /= 10;
  }
  code[FBL_CODE_LEN] = '\0';
  return FBL_OK;
}

static void sooner(uint64_t *deadline, uint64_t at) {
  if (at < *deadline) *deadline = at;
}

uint64_t fbl_deadline(const fbl_link *l) {
  uint64_t d = FBL_NO_DEADLINE;
  if (l->pairing) sooner(&d, l->pair_until);
  if (!l->connected) return d;
  if (l->blocked) sooner(&d, l->blocked_until);
  // Nothing goes while the transport is full, so what's due then waits for it.
  if (l->open_pending) sooner(&d, l->blocked && l->open_at < l->blocked_until ? l->blocked_until : l->open_at);
  if (l->sending && l->tx_offset == l->tx_len) sooner(&d, l->tx_at);
  if (l->role == FBL_PHONE && l->has_key && !l->pairing && (l->hello_waiting || !l->active.valid)) {
    sooner(&d, l->hello_at);
  }
  return d;
}

fbl_result fbl_tick(fbl_link *l, uint64_t now) {
  if (!enter(l)) return FBL_REENTERED;
  return leave(l, now, FBL_OK);
}
