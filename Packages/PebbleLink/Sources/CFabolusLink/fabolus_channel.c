#include "fabolus_channel.h"

#include <string.h>

enum { UNVERIFIED = 1, HAS_PUMP_TIME = 2, STATE_LEN = 49, ANSWER_LEN = 14, ASK_LEN = 9, HEARD_LEN = 3 };

// Goes along a message, either way: reading fills what it's given, writing writes it.
typedef struct {
  uint8_t *out;
  const uint8_t *in;
} cursor;

static uint32_t number(cursor *c, uint32_t v, int bytes) {
  uint32_t read = 0;
  for (int i = 0; i < bytes; i++) {
    if (c->out) *c->out++ = (uint8_t)(v >> (8 * i));
    if (c->in) read |= (uint32_t)*c->in++ << (8 * i);
  }
  return c->in ? read : v;
}

static void go_along_bolus(cursor *c, fch_bolus *b) {
  b->id = number(c, b->id, 4);
  b->serial = number(c, b->serial, 4);
  b->pump_clock = number(c, b->pump_clock, 4);
}

static void go_along_state(cursor *c, fch_state *s) {
  s->version = (uint8_t)number(c, s->version, 1);
  s->phase = (uint8_t)number(c, s->phase, 1);
  s->failure = (uint8_t)number(c, s->failure, 1);
  s->model = (uint8_t)number(c, s->model, 1);
  s->holds = number(c, s->holds, 1) != 0;
  s->connection = number(c, s->connection, 4);
  s->api_major = (uint16_t)number(c, s->api_major, 2);
  s->api_minor = (uint16_t)number(c, s->api_minor, 2);
  s->serial = number(c, s->serial, 4);
  s->arm_version = number(c, s->arm_version, 4);
  s->msp_version = number(c, s->msp_version, 4);
  s->model_number = number(c, s->model_number, 4);
  s->pump_clock = number(c, s->pump_clock, 4);
  s->clock_age_ms = number(c, s->clock_age_ms, 4);
  go_along_bolus(c, &s->last_bolus);
}

static void go_along(cursor *c, fch_message *m) {
  switch (m->kind) {
    case FCH_HELLO: m->version = (uint8_t)number(c, m->version, 1); break;
    case FCH_ASK:
      m->id = number(c, m->id, 4);
      m->deadline_sec = (uint16_t)number(c, m->deadline_sec, 2);
      m->channel = (uint8_t)number(c, m->channel, 1);
      m->opcode = (uint8_t)number(c, m->opcode, 1);
      break;
    case FCH_STATE: go_along_state(c, &m->state); break;
    case FCH_ANSWER: {
      const uint32_t flags = (m->unverified ? UNVERIFIED : 0u) | (m->has_pump_time ? HAS_PUMP_TIME : 0u);
      m->id = number(c, m->id, 4);
      m->outcome = (uint8_t)number(c, m->outcome, 1);
      m->why = (uint8_t)number(c, m->why, 1);
      m->error = (uint8_t)number(c, m->error, 1);
      const uint32_t read = number(c, flags, 1);
      m->unverified = read & UNVERIFIED;
      m->has_pump_time = read & HAS_PUMP_TIME;
      m->opcode = (uint8_t)number(c, m->opcode, 1);
      m->pump_time = number(c, m->pump_time, 4);
      break;
    }
    case FCH_EVENTS: m->events = number(c, m->events, 4); break;
    case FCH_HEARD:
      m->channel = (uint8_t)number(c, m->channel, 1);
      m->opcode = (uint8_t)number(c, m->opcode, 1);
      break;
    case FCH_GIVE: m->id = number(c, m->id, 4); break;
    case FCH_GIVEN:
      m->id = number(c, m->id, 4);
      m->outcome = (uint8_t)number(c, m->outcome, 1);
      go_along_bolus(c, &m->last_bolus);
      break;
    case FCH_NOTHING: break;
  }
}

// How long each is without its cargo, and whether it has any. 0 for one that isn't known.
static size_t length_of(uint8_t kind, bool *carries) {
  *carries = kind == FCH_ASK || kind == FCH_ANSWER || kind == FCH_HEARD;
  switch (kind) {
    case FCH_HELLO: return 2;
    case FCH_ASK: return ASK_LEN;
    case FCH_STATE: return STATE_LEN + 1;
    case FCH_ANSWER: return ANSWER_LEN;
    case FCH_EVENTS: return 5;
    case FCH_HEARD: return HEARD_LEN;
    case FCH_GIVE: return 5;
    case FCH_GIVEN: return 18;
    default: return 0;
  }
}

bool fch_is(const uint8_t *data, size_t len) {
  bool carries;
  return len > 0 && length_of(data[0], &carries) > 0;
}

bool fch_read(const uint8_t *data, size_t len, fch_message *out) {
  bool carries;
  memset(out, 0, sizeof(*out));
  const size_t least = len > 0 ? length_of(data[0], &carries) : 0;
  // A later version may add to the end of one that carries nothing.
  if (least == 0 || len < least || (carries && len - least > FCH_MAX_CARGO)) return false;
  cursor c = {.in = data + 1};
  out->kind = (fch_kind)data[0];
  go_along(&c, out);
  if (carries) {
    out->cargo = data + least;
    out->len = (uint8_t)(len - least);
  }
  return true;
}

size_t fch_write(const fch_message *m, uint8_t out[FCH_MAX]) {
  bool carries;
  const size_t least = length_of((uint8_t)m->kind, &carries);
  if (least == 0) return 0;
  fch_message copy = *m;
  cursor c = {.out = out + 1};
  out[0] = (uint8_t)m->kind;
  go_along(&c, &copy);
  if (!carries || m->len == 0) return least;
  memcpy(out + least, m->cargo, m->len);
  return least + m->len;
}
