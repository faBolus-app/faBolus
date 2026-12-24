// The messages by which faBolus reaches the pump through the watch (link/PUMP.md), for both ends.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
  FCH_VERSION = 1,
  FCH_MAX_CARGO = 255,
  // The longest message: an answer, all of it.
  FCH_MAX = 14 + FCH_MAX_CARGO,
};

typedef enum {
  FCH_NOTHING,
  FCH_HELLO = 'H',
  FCH_ASK = 'A',
  FCH_STATE = 'S',
  FCH_ANSWER = 'R',
  FCH_EVENTS = 'E',
  FCH_HEARD = 'L',
  // Either way: the other is to let go of the pump, so that this one can pair with it; and what came of that.
  FCH_GIVE = 'G',
  FCH_GIVEN = 'Y',
} fch_kind;

// What came of asking the other to let go.
typedef enum {
  // It holds no pump, now or already before.
  FCH_LET_GO,
  // A bolus is on its way, or insulin goes some other way that must be seen to its end.
  FCH_KEEPS_FOR_BOLUS,
  // Nobody knows yet whether a bolus was given.
  FCH_KEEPS_FOR_UNKNOWN,
  // It couldn't delete its pairing.
  FCH_KEEPS_UNDELETED,
} fch_given;

// The last bolus that the one who says it gave, or may have: the pump's number for it, that pump, and its clock when it
// gave its permission. An `id` of 0 is none.
typedef struct {
  uint32_t id, serial, pump_clock;
} fch_bolus;

typedef struct {
  uint8_t version, phase, failure, model;
  // The pairing is the watch's. Without it, a phase is of a pairing that's being made.
  bool holds;
  uint32_t connection;
  uint16_t api_major, api_minor;
  uint32_t serial, arm_version, msp_version, model_number;
  // 0 for not read; how long ago, when the message was made.
  uint32_t pump_clock, clock_age_ms;
  fch_bolus last_bolus;
} fch_state;

typedef struct {
  fch_kind kind;
  // FCH_ASK and FCH_ANSWER, FCH_GIVE and FCH_GIVEN.
  uint32_t id;
  uint16_t deadline_sec;
  // FCH_ASK, FCH_HEARD, and the opcode of FCH_ANSWER.
  uint8_t channel, opcode;
  // FCH_ANSWER; the outcome of FCH_GIVEN too, an fch_given.
  uint8_t outcome, why, error;
  bool unverified, has_pump_time;
  uint32_t pump_time;
  uint32_t events;
  // FCH_GIVEN.
  fch_bolus last_bolus;
  // FCH_HELLO.
  uint8_t version;
  fch_state state;
  const uint8_t *cargo;
  uint8_t len;
} fch_message;

// Whether a message on the link is one of these, rather than the remote contract's.
bool fch_is(const uint8_t *data, size_t len);
// False for one that isn't whole, or of a kind this end doesn't know. `cargo` points into `data`.
bool fch_read(const uint8_t *data, size_t len, fch_message *out);
// How long it is; 0 when it can't be written.
size_t fch_write(const fch_message *m, uint8_t out[FCH_MAX]);

#ifdef __cplusplus
}
#endif
