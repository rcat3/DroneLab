#ifndef RCAT_COMM_H
#define RCAT_COMM_H

/*
 * The comm channel: the board sends the wearer's voice, after the voice
 * effect, to a phone over Bluetooth LE, and the phone passes it on to the
 * group (a Mumble server). The board only sends while the wearer talks: while
 * push to talk is held, or, in voice mode, while it hears them speak.
 *
 * The board is a Bluetooth peripheral the phone connects to, advertising
 * COMM_SERVICE_UUID under the phone remote's name (DroneLab- and four
 * letters). The service has two characteristics:
 *
 *   COMM_TO_PHONE_UUID (notify): messages from the board
 *     0x01 sound:  01, seq (2 bytes), flags, then one Opus packet: 20 ms of
 *                  mono at 16 kHz. seq counts packets, little endian, and
 *                  wraps. flags bit 0 marks the first packet of a
 *                  transmission, bit 1 the last; the last one has no Opus
 *                  data, and only says it's over.
 *     0x02 status: 02, version (COMM_VERSION), mode (comm_mode_t), flags
 *                  (bit 0 sending, bit 1 voice heard, bit 2 the talk button
 *                  is connected, see talk_button.h; bit 3 recording; bit 4
 *                  someone talking in another direct comms group nearby,
 *                  from COMM_VERSION 6; bit 5 boards with another version
 *                  of direct comms nearby, which can't be heard, from
 *                  COMM_VERSION 7), the
 *                  battery (its percent, bit 7 set while charging; 0xFF
 *                  not known; from COMM_VERSION 6), this board's direct
 *                  comms id (4, little endian, direct_own_id; from
 *                  COMM_VERSION 10), when the phone turns
 *                  notifications on, when any of it changes, and every few
 *                  seconds.
 *
 *   COMM_FROM_PHONE_UUID (write): messages from the phone
 *     0x01 talk:   01, then 1 to talk or 0 to stop (push to talk from the
 *                  phone, or a button paired with it)
 *     0x02 mode:   02, then a comm_mode_t
 *     0x0A record: 0A, 1 to start recording or 0 to stop, flags (bit 0 the
 *                  speaker's voice effect rather than the comm voice, bit 1
 *                  a sync beep to start), and optionally a preset to record
 *                  through: the speaker's effect is that one while it
 *                  records, and the wearer's own after, which isn't changed
 *                  (from COMM_VERSION 22). With flags bit 2, it doesn't
 *                  record, but holds the speaker's effect at the preset
 *                  (1) or lets it go (0): the phone's mic is recording,
 *                  and the speaker's to sound the same (from COMM_VERSION
 *                  22).
 *     0x1C level:  1C, 1 to have the voice's level (0x1C below) for the
 *                  next 5 s, sent again to keep it coming, or 0 to stop
 *                  (from COMM_VERSION 22). While it records, the board sends
 *                  what it hears, the whole time, as 0x0A below, at a higher
 *                  bitrate, and nothing else: no talking, to the server or
 *                  direct, and nothing heard directly passed on. It stops if
 *                  the phone goes. With the beep, the speaker beeps, and the
 *                  same beep's in the recording, as the Voice Lab's.
 *     0x04 server: 04, flags (bit 0 connected to the server, bit 1
 *                  connecting, bit 2 the voice is going over UDP), how many
 *                  others are in the channel, the wearer's own avatar's slot
 *                  (COMM_AVATAR_NONE for none), then the channel's name, in
 *                  UTF-8. When any of it changes, and when the board's
 *                  status first comes.
 *     0x05 hearing: 05, then for each of those talking on the channel, in
 *                  the order they started: their avatar's slot, how they're
 *                  heard (comm_transport_t: the server or direct), and their
 *                  name, in UTF-8, ending in a newline. The app cuts them
 *                  down to fit, and ends with a "+3" (slot COMM_AVATAR_NONE)
 *                  for three more that didn't. Just 05 when nobody is. When
 *                  it changes, as above.
 *     0x06 avatar: 06, slot (below COMM_AVATAR_SLOTS), flags (bit 0 the
 *                  first piece, bit 1 the last, bit 2 asks for an ack), then
 *                  a piece of the picture: comm_avatar_size() pixels square,
 *                  RGB565, little endian, a row at a time from the top. The
 *                  pieces of a picture come in order; a first piece starts
 *                  the slot afresh. The phone sends them without waiting
 *                  for a response, a few at a time, waiting for the ack of
 *                  the last of each few, so as not to overrun the board.
 *     0x0B command: 0B, flags (bit 0 from the server), then a command for
 *                  the others (see others.h). From the server: who it's from,
 *                  their name's length (1) then their name, in UTF-8, then
 *                  the command, for this board's devices, without its
                  signature: the phone's checked it (others.h). Otherwise it's
 *                  the wearer's, to send over direct comms: how many boards
 *                  it's for (1, 0 for all of them), their ids (4 bytes each,
 *                  little endian, as 0x08's), then the command, signed.
 *                  With bit 1 (from COMM_VERSION 19), the wearer's own, for
 *                  this board's Vibe toys to follow along with what they
 *                  send others: what to do on alone (others_run_own), right
 *                  after the flags.
 *     0x11 identity: 11, then the wearer's public key (32 bytes): who
 *                  they are to the others, for commands sent to this board
 *                  alone (others_set_owner). Each time it connects (from
 *                  COMM_VERSION 10).
 *     0x12 binding: 12, then the wearer's Ed25519 signature (64 bytes) of
 *                  "dronelab-board\n" and this board's direct comms id (4,
 *                  little endian, as the status gives it): that the board's
 *                  theirs, for its hello (direct.h). Each time it connects,
 *                  and whenever the id changes (from COMM_VERSION 10).
 *     0x10 rules:  10, flags (bit 0 the first piece: the document starts
 *                  afresh, bit 1 the last), then a piece of the wearer's
 *                  rules (rules.h): who may control what, who's muted, and
 *                  how the toys are laid out. Kept, and gone by once the
 *                  last piece has come and it's good. Sent whenever they
 *                  change, and when it connects if /version's "rules" isn't
 *                  their hash (from COMM_VERSION 16).
 *     0x13 talk to: 13, who to (comm_to_t), flags (bit 0 the person's on
 *                  the server, so they can be talked to through it), then
 *                  for one person their public key (32), then the name to
 *                  show (the channel's, the group's or theirs), in UTF-8.
 *                  Each time it connects, and when any of it changes (from
 *                  COMM_VERSION 11). In its place, the board talks to the
 *                  channel or group last picked.
 *     0x14 pairs:  14, flags (bit 0 the first piece: the list starts
 *                  afresh), then for each person: their public key (32) and
 *                  the key the two wearers share (16), for talking to them
 *                  alone over direct comms (direct_add_pair). Each time it
 *                  connects and when there's a new one, in pieces if it's
 *                  long (from COMM_VERSION 11).
 *     0x16 direct voice: 16, seq (2, not used), flags (bit 0 first, bit 1
 *                  last), then an Opus packet (at most 160 bytes, as direct
 *                  comms sends): voice for the board to send to its direct
 *                  comms group as a transmission of its own, numbered as
 *                  its own, paced by the phone, 20 ms a packet. Dropped
 *                  while the wearer talks. For the app's developer options:
 *                  its voice auto responder (from COMM_VERSION 13).
 *     0x18 mic:    18, flags (bit 0 the phone's mic talks, bit 1 it's
 *                  sending, bit 2 its talking was refused just now; bits 1
 *                  and 2 for the screen, as the board's own): with bit 0, the
 *                  talk button and the screen's hold don't talk from the
 *                  board but say so to the phone (0x18 talk held), for the
 *                  phone's mic, and there's no voice mode. Back to the
 *                  board's own mic when the phone goes (from COMM_VERSION
 *                  15).
 *     0x19 favourites: 19, flags (bit 0 the first piece: the document
 *                  starts afresh; bit 1 the last), then a piece of the
 *                  wearer's favourite patterns' document (patterns.h), up
 *                  to RCAT_HAL_PATTERNS_SIZE bytes in all: kept in flash,
 *                  for the Toys feature's Patterns page (from COMM_VERSION
 *                  18).
 *     0x1A picture: 1A, flags (bit 0 the start, bit 1 the end, bit 2 asks
 *                  for an ack), then for the start: its length (4, little
 *                  endian, at most PICTURES_MAX_BYTES), what it is
 *                  (PICTURES_JPEG or PICTURES_GIF) and its SHA-256 (32); for
 *                  the end, nothing; or else the next piece of it, in order:
 *                  a picture someone's sent, over the server, for this
 *                  board's screen (pictures.h), once the command to show it's
 *                  been taken (0x0F heard, done). Sent as avatars are, a
 *                  few pieces at a time, waiting for the ack of the last of
 *                  each few (from COMM_VERSION 20).
 *     0x1B sound:  1B, as 0x1A, but a sound for the speaker (sounds.h):
 *                  its length's at most SOUNDS_MAX_BYTES, and what it is
 *                  AUDIO_SENT_OPUS or AUDIO_SENT_FILE; given once the
 *                  command to play it's been taken (from COMM_VERSION 21).
 *     0x1D storage: 1D, flags (bit 0 the start, bit 1 the end, bit 2 asks
 *                  for an ack, bit 3 gives up on the file: nothing follows,
 *                  and the unit deletes what it has), then for the start: what it is (0 a picture,
 *                  1 a sound), its length (4, little endian), its SHA-256
 *                  (32) and its name, with its extension (ASCII, at most 64
 *                  bytes: storage_save.h says what's allowed); for the end,
 *                  nothing; or else where this piece goes (4, little endian,
 *                  from 0) and the piece itself, in order: a file for the SD
 *                  card's pictures or sounds folder, kept as a file, added to
 *                  the unit's lists and used from then on like any other
 *                  there. A piece that isn't where the file's got to is
 *                  left out, for the phone to send again from there (the
 *                  ack says where). From COMM_VERSION 24.
 *     0x0E update: 0E, flags (bit 0 the start, bit 1 the end, bit 2 asks
 *                  for an ack), then for the start: the firmware's length
 *                  (4, little endian), the board it's for
 *                  (RCAT_BOARD_NAME, UTF-8), and optionally a newline and
 *                  its version, for the screen; for the end, nothing; or else
 *                  where it goes (4, little endian, from 0) and the next
 *                  piece of the firmware (dronelab.bin, the app's part of a
 *                  build). The phone sends a few pieces without waiting,
 *                  asking for an ack with the last of them, as for avatars. Pieces that aren't where the board's got to are
 *                  left out, for the phone to send again from there. See
 *                  updater.h. From COMM_VERSION 7, if /version says
 *                  "update": 1.
 *   Messages from the phone are at most RCAT_HAL_BLE_PEER_MSG_MAX bytes (244,
 *   and from COMM_VERSION 7 /version's "msgmax" says), and no more than the
 *   MTU allows; before COMM_VERSION 3, 64.
 *
 *   COMM_TO_PHONE_UUID, as well:
 *     0x06 avatar ack: 06, slot, flags (bit 0 the picture's all there, bit
 *                  1 it's the right size), then how many bytes have come,
 *                  32 bits little endian. For each piece that asks, and for
 *                  the last.
 *     0x1A picture ack: 1A, flags (bit 0 done: it's the end's, bit 1 all's
 *                  well: for the end, it's here and came to its hash), then
 *                  how much of it's come (4, little endian). For each piece
 *                  that asks, and the end.
 *     0x1B sound ack: 1B, then as 0x1A's, for a sound's pieces (from
 *                  COMM_VERSION 21).
 *     0x1D storage ack: 1D, flags (bit 0 done: it's the end's, bit 1 all's
 *                  well), how much of the file's come (4, little endian),
 *                  then what came of it (save_result_t, storage_save.h). For
 *                  the start, each piece that asks, and the end (from
 *                  COMM_VERSION 24).
 *     0x0A recorded sound: as 0x01 sound, while recording, at 48 kb/s.
 *     0x1C level:  1C, the loudest of the voice in the last 100 ms, as it's
 *                  sent or recorded (after the effect and the gain), in dB
 *                  of full scale, signed, -60 to 0: every 100 ms while the
 *                  phone wants it (from COMM_VERSION 22).
 *     0x07 direct sound: 07, the sender's id (32 bits, little endian), seq
 *                  (16), flags, then the Opus packet: another board's voice,
 *                  heard over direct comms (see direct.h), as 0x01's; flags
 *                  bit 2 marks voice for this board's wearer alone (from
 *                  COMM_VERSION 11).
 *     0x13 talked: 13, what (0 a transmission started, 1 it ended, 2 it
 *                  was refused: nobody would hear it), flags (bit 0 voice
 *                  mode started it, bit 1 it goes over direct comms, bit 2
 *                  to one person alone): for the app's tones (from
 *                  COMM_VERSION 11). Not for recording.
 *     0x18 talk held: 18, 1 held or 0 let go: the talk button or the
 *                  screen's hold, while the phone's mic talks (0x18 mic),
 *                  for the phone to talk; each change, and again each
 *                  second while held (from COMM_VERSION 15).
 *     0x08 direct peer: 08, a board's id (32), how strong it's heard (dBm,
 *                  signed), flags (bit 0 talking, bit 1 versions follow,
 *                  bit 2 its wearer's key follows, bit 3 it isn't
 *                  listening to the group, so isn't counted on it), then, with bit 2, its
 *                  wearer's public key (32, from its hello: see direct.h;
 *                  from COMM_VERSION 10), then, with bit 1, its firmware's version's length (1) and
 *                  the version, and its phone's app's (0 long for none), then
 *                  its name: each board heard over direct comms, every couple
 *                  of seconds.
 *     0x17 direct caps: 17, a board's id (32, as 0x08's), then what its
 *                  wearer lets others control, as its hello says
 *                  (others_capabilities): after its 0x08, for a board whose
 *                  hello says (from COMM_VERSION 14).
 *     0x0C message: before COMM_VERSION 8, a message for the Terminal;
 *                  0x0F has taken its place.
 *     0x0F heard:  0F, flags (bit 0 heard over direct comms, bit 1 done:
 *                  taken, by the permission for its kind), what it is
 *                  (comm_heard_t), who it was for (OTHERS_SCOPE_*), the
 *                  sender's name's length (1) and the name, their public
 *                  key (32, from COMM_VERSION 10), with flags bit 2 its
 *                  counter (6, little endian: the sender's id for it, as
 *                  messages' reactions name it), then for a text,
 *                  the text, in UTF-8, or for a command, the command from
 *                  what to do on (others.h): a text or a command someone
 *                  sent this board, done or not, for the app's
 *                  conversations (from COMM_VERSION 8).
 *     0x15 copy:   15, the sender's key's first 8 bytes, the command's
 *                  counter (6, little endian, as 0x0F's), the broadcast it
 *                  came in (4, little endian: the sending board's counter
 *                  for it, the same in a copy another board passed on), how
 *                  strong it was heard (dBm, signed, from the last board it
 *                  came from), how many times it was passed on (relay
 *                  hops), and its length on the air (bytes): each copy of
 *                  a command heard over direct comms, the first included,
 *                  before its 0x0F, and those after it that are only
 *                  dropped, for the app's details of a text (from
 *                  COMM_VERSION 12).
 *     0x0D direct avatar: 0D, a board's id (32, as 0x08's), its avatar's
 *                  size (1, pixels square), the piece (1), how many pieces
 *                  (1), then up to 100 of its pixels, RGB565, little endian,
 *                  in rows: a board's avatar heard over direct comms, once
 *                  it's stopped changing (from COMM_VERSION 6).
 *     0x09 direct group: 09, a group's id (4 bytes), how strong it's heard
 *                  (dBm, signed), how many boards are in it, its channel,
 *                  flags (bit 0 Long Range), then its name:
 *                  each group heard about over direct comms, from their
 *                  beacons, every couple of seconds.
 *     0x0E update ack: 0E, flags (bit 0 done: the end's been dealt with,
 *                  bit 1 all's well, bit 2 it's all here and being
 *                  installed), what went wrong (update_result_t, 0 for
 *                  nothing), then how much of the firmware's come (4,
 *                  little endian). For the start, each piece that asks, and
 *                  the end. Done and well, the board restarts into the new
 *                  firmware a moment later, or once it's installed; if the
 *                  install fails, another done ack says why. The link may
 *                  well drop while it installs (see updater.c).
 *
 *   Taking turns (others.h, turns.h; from COMM_VERSION 29)
 *     0x21 share:  21, a sender's public key (32), then what to tell them:
 *                  turns.h's 0x59 state or 0x5A access, as it goes on the
 *                  wire. To the phone, which signs it for them and sends it
 *                  over the server (a sender's watch, 0x58, comes the other
 *                  way as a command from the server, 0x0B).
 *     0x22 stop:   22, 1 and flags (bit 0 locks) from the phone: the wearer
 *                  stopped there, so this unit does too; 22, 2 from the
 *                  phone: allowed again; 22, 3 and a sender's key (32): end
 *                  their turns, and stop what they set. To the phone, 22 and
 *                  flags (bit 0 the wearer's STOP is on here, which stops what
 *                  the phone runs too; bit 1 a toy is set to do something,
 *                  for the phone's floating STOP), whenever they change.
 *     0x23 turns:  23, flags (bit 0 the first piece, bit 1 the last), how
 *                  many in this one (at most 4), then for each who holds a
 *                  turn there: its key (32), its name's length and the name:
 *                  both ways, with one rule for all: who holds turns on this
 *                  side, said when it changes and every 30 s while there are
 *                  any. The unit wins if they disagree.
 *
 *   Both ways: the phone remote's requests (see remote.h), so the app can
 *   show the remote's page without joining the board's hotspot
 *     0x03 request: 03, id, flags (bit 0 the first piece, bit 1 the last),
 *                  then a piece of "METHOD /api/...\n" and the body. Pieces
 *                  of one request share an id; a new one drops the last.
 *     0x03 answer: 03, the request's id, flags as above, then a piece of
 *                  "200\n" and the JSON, "304\n" for a GET /api/state that's
 *                  the same as the last one sent, or "404\n".
 *   GET /version?app=<the app's version>&os=<Android or iPhone> tells the
 *   board the app's version and what it runs on (see comm_app_version and
 *   comm_app_os), and answers {"firmware": rcat_hal_firmware_version,
 *   "built": rcat_hal_firmware_built, "comm": COMM_VERSION, "avatar": the
 *   avatars' size in pixels, 0 if it doesn't show them, "avatars":
 *   COMM_AVATAR_SLOTS, and from COMM_VERSION 7, "board": RCAT_BOARD_NAME,
 *   "update": 1 if the app can update the firmware (0x0E), "msgmax": the
 *   longest message it takes from the phone (RCAT_HAL_BLE_PEER_MSG_MAX), and
 *   "msgs": how many it keeps before dropping the oldest, and from
 *   COMM_VERSION 16, "rules": the hash of the rules it has (rules.h, eight
 *   hex digits, 0 for none), and "edited": 1 if the wearer's switched
 *   something Off on the unit since, for the app to take on (GET /api/rules
 *   says what they are now), and from COMM_VERSION 18, "favs": the hash
 *   of the favourite patterns' document it has (patterns.h), and "favmax":
 *   the most it can keep, in bytes, 0 if it has nowhere to (it hasn't been
 *   flashed over USB since the place for them was added)}.
 *   GET /remote.html?h=<hash> answers with the page itself (remote_page.html),
 *   so the app shows the board's own version, or "304\n" if <hash>, eight
 *   hex digits of the page's 32-bit FNV-1a hash, says the app has it already.
 *
 * The link has to be paired, with the 6-digit code the board shows, before
 * any of it goes through (see rcat_hal_ble_peer_passkey in hal.h).
 *
 * The phone should ask for an MTU of 185 or more: the Opus packets are cut
 * down to fit, and with the smallest MTU there's only room for a poor 6 kb/s.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define COMM_SERVICE_UUID       "efe06e1b-a7ff-4823-bfbb-b3a82ea05849"
#define COMM_TO_PHONE_UUID      "efe06e1c-a7ff-4823-bfbb-b3a82ea05849"
#define COMM_FROM_PHONE_UUID    "efe06e1d-a7ff-4823-bfbb-b3a82ea05849"
/* The version of the messages here, in the status message, for the app to
 * tell what the board can do. Goes up by one with each change.
 *
 * Changes only ever add: a new message, a new flag, or new bytes on the end
 * of a message, which an older app or firmware leaves alone, and the other
 * side checks the version before counting on them. Never change what an
 * existing message or byte means: an older app or firmware would read it
 * the old way, with nothing to tell it otherwise.
 *   1  sound, status, talk and mode
 *   2  the phone remote's requests (0x03), GET /version, and pairing with a
 *      code; the status's bit 2, the talk button
 *   3  server (0x04), hearing (0x05) and avatars (0x06), from the phone, in
 *      messages up to 244 bytes; direct comms (0x07 to 0x09); recording
 *      (0x0A)
 *   4  commands for the others (0x0B)
 *   5  direct peers' firmware and app versions (0x08's bit 1)
 *   6  messages for the Terminal passed on to the app (0x0C), and messages
 *      for the app only (others.h); the battery in the status (0x02);
 *      direct comms' avatars (0x0D)
 *   7  updating the firmware from the app (0x0E, and /version's "board"
 *      and "update"); the status's bit 5, another version of direct comms
 *      nearby
 *   8  what others send the board, texts and commands, passed on to the app
 *      as it comes, done or not (0x0F), in place of 0x0C
 *   9  who's muted in the app (0x10)
 *  10  commands signed by their sender's identity key: the wearer's key
 *      (0x11), the sender's key in what's heard (0x0F), and who's muted by
 *      key (0x10)
 *  11  who talking goes to (0x13 from the phone), in place of the server or
 *      direct comms picked in the settings (/api/comm's "talk"); the pairs'
 *      keys for talking to one alone over direct comms (0x14); voice for
 *      the wearer alone (0x07's bit 2); and transmissions started, ended
 *      and refused (0x13 to the phone)
 *  12  each copy of a command heard over direct comms, and how it came
 *      (0x15), for the app's details of a text
 *  13  voice from the phone for direct comms (0x16), for the app's voice
 *      auto responder
 *  14  what other boards' wearers let others control (0x17)
 *  15  the phone's mic in place of the board's (0x18 from the phone), and
 *      the talk button or screen held for it (0x18 to the phone)
 *  16  the wearer's rules from the app (0x10 rules, in place of who's
 *      muted), with /version's "rules" and "edited", and GET /api/rules
 *  17  Vibe toys set as a whole (others.h 0x41), and custom patterns sent
 *      in parts (0x45)
 *  18  the wearer's favourite patterns from the app (0x19), with
 *      /version's "favs" and "favmax"
 *  19  the wearer's own Vibe commands, for their toys to follow along
 *      (0x0B's bit 1)
 *  20  Display commands (others.h): words and pictures on screen for a
 *      while, and pictures sent over the server, from the phone (0x1A)
 *  21  Sounds others play from the speaker (others.h 0x13), sent over the
 *      server, from the phone (0x1B)
 *  22  a preset to record through, or to hold the speaker at (0x0A); the
 *      voice's level (0x1C)
 *  23  the app's own remote: GET /api/screen (a snapshot of the screen),
 *      POST /api/nav and /api/picture, and the state's "pages" and "recv"
 *  24  pictures and sounds saved to the SD card (0x1D), GET and POST
 *      /api/storage
 *  25  a lease on the toys (0x1E, from the phone): the toys stop if it
 *      isn't sent again in time, for a Guide's HiveSight session
 *  26  recording the microphone dry (0x0A flag 0x08), with no effect, for
 *      the HiveSight Guide's own effects on the computer; HiveMind voice
 *      held (0x1F, from the phone) for a HiveSight session: the board
 *      doesn't talk, on the server or direct comms, but records, and
 *      direct comms stay up
 *  27  the SD card's screenshots: GET /api/shots, GET /api/shot, POST
 *      /api/shots?del=
 *  28  the talk button as the phone's E-stim STOP (0x18 flag 0x08 from the
 *      phone: it doesn't talk; 0x18 flag 0x02 to the phone: it's down).  The
 *      remote's keys are told apart: 0x18 to the phone has the held key's
 *      number (4 bytes) after the flags, and the phone's 0x18 can end with
 *      the number of the one that's STOP (0: any) and flag 0x10 to learn
 *      one (no key talks)
 *  29  taking turns (turns.h): who may send is decided here, for Vibe,
 *      Display and Sounds, and told to the senders watching through the
 *      phone (0x21); the wearer's STOP locks commands out here too (0x22);
 *      the wearer's rules' section 0x05; and who holds turns on each side,
 *      with one rule for all (0x23)
 *  30  E-stim commands and sharing messages (0x58 to 0x5B) heard over
 *      direct comms are passed up to the phone (0x0F kinds ESTIM and
 *      SHARE), and a sender's watch is answered over direct comms too;
 *      E-stim offered by the phone (0x24) is said in the direct hello's
 *      caps; 0x5C, a state and its access in one, is passed up too
 *  31  0x1F's second byte 2: voice held and the toys take no one's commands
 *      (a HiveSight session): Vibe (a STOP too), Display and Sounds commands from
 *      others are refused, and nothing is offered in the direct hello
 *  32  the status's bit 6: the Toy Visualizer is showing and the phone offers
 *      E-stim, so the phone sends 0x25 every 100 ms (and only then): seq, then
 *      for A and B the level (0..255) and the pulse period (10..240, 0 none) */
#define COMM_VERSION            32

/* Who's heard at once, at most, and the longest name kept, in bytes. */
#define COMM_HEARING_MAX        4
#define COMM_NAME_MAX           24

/* Avatars: pictures of those on the channel, sent by the phone. */
#define COMM_AVATAR_SLOTS       16
#define COMM_AVATAR_NONE        0xFF

typedef enum
{
    COMM_SERVER_UNKNOWN,        // no phone, or an app from before COMM_VERSION 3
    COMM_SERVER_OFF,
    COMM_SERVER_CONNECTING,
    COMM_SERVER_CONNECTED,
} comm_server_t;

typedef enum
{
    COMM_PUSH_TO_TALK,
    COMM_VOICE,         // talks whenever it hears the wearer speak
    COMM_MODE_COUNT,
} comm_mode_t;

/* Set up the Bluetooth service, and start the channel if it was on when the
 * board was last switched off. Call it once at startup, after LVGL and before
 * anything else uses Bluetooth. */
void comm_init(void);

/* True on boards that can run it: Bluetooth that a phone can connect to, and
 * voice effects. */
bool comm_available(void);

/* Switch it on (the board advertises, for the phone to connect) or off (the
 * phone is dropped). Remembered for the next startup. comm_start() returns
 * false if Bluetooth didn't start. */
bool comm_start(void);
void comm_stop(void);
bool comm_running(void);

comm_mode_t comm_mode(void);
void comm_set_mode(comm_mode_t mode);

/* How talking goes: to the server, through the phone, or board to board
 * over direct comms (direct.h); never both. */
typedef enum
{
    COMM_TALK_SERVER,
    COMM_TALK_DIRECT,
    COMM_TALK_COUNT,
} comm_transport_t;

/* Who talking goes to: the channel on the server, the direct comms group,
 * or one person alone, as the app picks (0x13). One person goes over direct
 * comms if their board's about, else over the server, if the app says
 * they're on it. Decided as each transmission starts: if nobody would hear
 * it, it doesn't start, and the app's told (0x13), for a tone. */
typedef enum
{
    COMM_TO_SERVER,
    COMM_TO_DIRECT,
    COMM_TO_PERSON,
    COMM_TO_COUNT,
} comm_to_t;

/* Talk to the server's channel or the direct comms group. Remembered, for
 * the next startup; one person isn't. */
void comm_talk_to_channel(comm_transport_t channel);
/* Who talking goes to just now: comm_talk_to(), but the direct channel in
 * place of the server's while there's no phone to reach it through. */
comm_to_t comm_talk_to_now(void);

comm_to_t comm_talk_to(void);
const char *comm_talk_to_name(void);            // the channel, group or person, to show; from the UI loop
comm_transport_t comm_talk_now(void);           // how talking would go now, or is going
bool comm_talk_heard(void);                     // whether anyone would hear it now
bool comm_talk_refused(void);                   // talking was refused just now, as nobody would hear it

/* True while the phone's recording (0x0A). */
bool comm_recording(void);

/* The voice effect for what's sent: -1 for the same as the speaker's, else a
 * voice effect preset. Remembered. */
void comm_set_voice_effect(int preset);
int comm_voice_effect(void);

/* Push to talk from the screen, in either mode. */
void comm_set_talk(bool talk);

bool comm_phone_connected(void);

/* A message for the phone, queued with what others sent it (in order, and kept a little while if the link's full):
 * for the messages others.c has for it (0x21 to 0x23). From the UI loop. */
void comm_send_to_phone(const uint8_t *msg, size_t len);

/* The messages taking turns uses (see above) */
#define COMM_MSG_SHARE          0x21
#define COMM_MSG_STOP           0x22
#define COMM_MSG_TURNS          0x23
#define COMM_MSG_ESTIM_TRACE    0x25    // from the phone: what the E-stim box runs at, while the status asks for it (bit 6)
#define COMM_MSG_ESTIM          0x24    // from the phone: it offers E-stim (1) or not (0), for the unit's hello over direct comms

/* What someone sent this board, for the app (0x0F). */
typedef enum
{
    COMM_HEARD_TEXT,        // a text, for the app only
    COMM_HEARD_DISPLAY,     // a command for the Display unit's screen: words or a picture
    COMM_HEARD_VIBE,        // a command for Vibe toys
    COMM_HEARD_TEXT_PART,   // a part of a long text, for the app to put together
    COMM_HEARD_CALL,        // a call's signal (OTHERS_CALL), for the app
    COMM_HEARD_INVITE,      // an invitation to a direct channel (OTHERS_INVITE), for the app
    COMM_HEARD_REACTION,    // a reaction to a message (OTHERS_REACTION), for the app
    COMM_HEARD_SOUND,       // a command to play a sound from the speaker (from COMM_VERSION 21)
    COMM_HEARD_ESTIM,       // an E-stim command heard over direct comms, the phone's to decide (from COMM_VERSION 30)
    COMM_HEARD_SHARE,       // a sharing message (turns.h, 0x58 to 0x5C) heard over direct comms (from COMM_VERSION 30)
} comm_heard_t;

/* Pass on to the app what someone sent: a text, or a command and whether it
 * was done (others.h), with who sent it (their name and 32-byte key) and who
 * it was for (OTHERS_SCOPE_*); data is the text, or the command from what to
 * do on. From the UI loop. */
void comm_heard_to_phone(comm_transport_t via, const char *from, const uint8_t *key, uint64_t counter,
                         comm_heard_t what, uint8_t scope, bool done, const uint8_t *data, size_t len);

/* Tell the app about a copy of a command heard over direct comms (each one
 * heard, the first included, before the command's passed on): the sender's
 * key (its first OTHERS_ID_LEN bytes are sent), the command's counter, and
 * how it came (others_radio_t). From the UI loop. */
void comm_copy_to_phone(const uint8_t *key, uint64_t counter, uint32_t broadcast, int8_t rssi, uint8_t hops,
                        uint8_t len);

/* True while it's sending the voice to the phone. */
bool comm_sending(void);

/* True while the phone has asked it to talk, which carries on, in either
 * mode, until the phone says stop. */
bool comm_phone_talking(void);

/* True while voice mode hears the wearer, whether or not a phone is there to
 * send to. */
bool comm_voice_heard(void);

/* What the phone says about the server (see 0x04 above). From the UI loop. */
comm_server_t comm_server(void);
bool comm_server_udp(void);
int comm_server_others(void);          // others in the channel
const char *comm_server_channel(void);  // its name, or ""

/* Who's talking on the channel, as the phone says (0x05), in the order they
 * started. The last may be "+2" and the like, for more that didn't fit.
 * From the UI loop. */
int comm_hearing_count(void);
const char *comm_hearing_name(int index);
int comm_hearing_avatar(int index);     // its slot, or COMM_AVATAR_NONE
int comm_hearing_transport(int index);  // comm_transport_t: how they're heard

/* Avatars. The UI says how big it shows them, in pixels, before the phone
 * connects; 0, as it starts, means it doesn't, and the phone sends none. */
void comm_set_avatar_size(int px);
int comm_avatar_size(void);
int comm_own_avatar(void);              // the wearer's slot, or COMM_AVATAR_NONE
/* A slot's picture (see 0x06), or NULL if it hasn't all come. */
const uint16_t *comm_avatar(int slot);
/* Goes up by one whenever a picture comes in, for the UI to redraw. */
uint32_t comm_avatar_changes(void);

/* The name it advertises. */
const char *comm_name(void);

/* Let a new phone pair, for COMM_PAIRING_MS, or shut it again. Phones
 * paired already can always connect. comm_pairing_left() is how long it's
 * open for still, 0 when it's shut. comm_allow_pairing_for() opens it for
 * as long as it's told, 0 to shut it: a new unit's first phone gets
 * COMM_FIRST_PAIRING_MS, with the app still to install, perhaps. */
#define COMM_PAIRING_MS         120000
#define COMM_FIRST_PAIRING_MS   300000
void comm_allow_pairing(bool allow, uint32_t now_ms);
void comm_allow_pairing_for(uint32_t ms, uint32_t now_ms);
uint32_t comm_pairing_left(uint32_t now_ms);

/* The connected app's version, as it said, or "" if it hasn't. */
const char *comm_app_version(void);
/* What the app runs on, as it said: "Android" or "iPhone", "" if it didn't
 * say. */
const char *comm_app_os(void);

/* Answer the phone. Call it every 50 ms or so, from the UI loop. */
void comm_poll(uint32_t now_ms);

#endif
