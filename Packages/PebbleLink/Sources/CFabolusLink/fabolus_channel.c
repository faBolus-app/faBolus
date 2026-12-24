#include "fabolus_channel.h"

#include <string.h>

enum { UNVERIFIED = 1, HAS_PUMP_TIME = 2, STATE_LEN = 53, ANSWER_LEN = 14, ASK_LEN = 9, HEARD_LEN = 3 };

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
  s->record = number(c, s->record, 4);
}

static int32_t signed_number(cursor *c, int32_t v) { return (int32_t)number(c, (uint32_t)v, 4); }

static void go_along_dose(cursor *c, fch_dose *d) {
  d->age_ms = number(c, d->age_ms, 4);
  d->iob_age_sec = number(c, d->iob_age_sec, 4);
  int32_t *const all[] = {&d->now_mu,  &d->later_mu, &d->duration_sec, &d->carbs,       &d->food_mu,
                          &d->glucose, &d->iob_mu,   &d->correction,   &d->carb_part_mu};
  for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) *all[i] = signed_number(c, *all[i]);
}

static void go_along_outcome(cursor *c, fch_outcome *o) {
  o->state = (uint8_t)number(c, o->state, 1);
  o->why = (uint8_t)number(c, o->why, 1);
  o->delivered_mu = signed_number(c, o->delivered_mu);
  o->bolus_id = number(c, o->bolus_id, 4);
  o->pump_clock = number(c, o->pump_clock, 4);
  o->later_runs = number(c, o->later_runs, 1) != 0;
  o->now_delivered_mu = signed_number(c, o->now_delivered_mu);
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
    case FCH_BOLUS:
      m->id = number(c, m->id, 4);
      go_along_dose(c, &m->dose);
      break;
    case FCH_DECIDED:
      m->id = number(c, m->id, 4);
      m->outcome = (uint8_t)number(c, m->outcome, 1);
      m->why = (uint8_t)number(c, m->why, 1);
      break;
    case FCH_OUTCOME: go_along_outcome(c, &m->bolus); break;
    case FCH_HOW: break;
    case FCH_CANCEL:
      m->id = number(c, m->id, 4);
      m->cancels = (uint8_t)number(c, m->cancels, 1);
      m->bolus_id = number(c, m->bolus_id, 4);
      break;
    case FCH_CANCELLED:
      m->id = number(c, m->id, 4);
      m->outcome = (uint8_t)number(c, m->outcome, 1);
      m->bolus_id = number(c, m->bolus_id, 4);
      break;
    case FCH_NOTHING: break;
  }
}

// Whether it ends in a request's ID.
static bool names_request(uint8_t kind) {
  return kind == FCH_BOLUS || kind == FCH_OUTCOME || kind == FCH_HOW || kind == FCH_CANCEL;
}

// How long each is without its cargo, and whether it has any. 0 for one that isn't known.
static size_t length_of(uint8_t kind, bool *carries) {
  *carries = kind == FCH_ASK || kind == FCH_ANSWER || kind == FCH_HEARD || names_request(kind);
  switch (kind) {
    case FCH_HELLO: return 2;
    case FCH_ASK: return ASK_LEN;
    case FCH_STATE: return STATE_LEN + 1;
    case FCH_ANSWER: return ANSWER_LEN;
    case FCH_EVENTS: return 5;
    case FCH_HEARD: return HEARD_LEN;
    case FCH_GIVE: return 5;
    case FCH_GIVEN: return 18;
    case FCH_BOLUS: return 49;
    case FCH_DECIDED: return 7;
    case FCH_OUTCOME: return 20;
    case FCH_HOW: return 1;
    case FCH_CANCEL: return 10;
    case FCH_CANCELLED: return 10;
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
  if (names_request(data[0])) {
    // Only a cancel may name none. Text with an end in it isn't an ID.
    if (len - least >= FCH_ID_SIZE || (len == least && data[0] != FCH_CANCEL)) return false;
    memcpy(out->request, data + least, len - least);
    if (strlen(out->request) != len - least) return false;
  } else if (carries) {
    out->cargo = data + least;
    out->len = (uint8_t)(len - least);
  }
  return true;
}

size_t fch_write(const fch_message *m, uint8_t out[FCH_MAX]) {
  bool carries;
  const size_t least = length_of((uint8_t)m->kind, &carries);
  if (least == 0) return 0;
  const bool names = names_request((uint8_t)m->kind);
  const size_t named = names ? strnlen(m->request, FCH_ID_SIZE) : 0;
  if (named == FCH_ID_SIZE || (names && named == 0 && m->kind != FCH_CANCEL)) return 0;
  fch_message copy = *m;
  cursor c = {.out = out + 1};
  out[0] = (uint8_t)m->kind;
  go_along(&c, &copy);
  if (names) {
    memcpy(out + least, m->request, named);
    return least + named;
  }
  if (!carries || m->len == 0) return least;
  memcpy(out + least, m->cargo, m->len);
  return least + m->len;
}
