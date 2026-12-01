# Adding support for another device with Claude or Codex

This application currently supports the legacy KingSmith protocol used by the
Skandika SF-2310. Support for another treadmill must be based on observed or
published protocol evidence. A model-name alias alone is not device support.

Claude and Codex can help analyze captures, implement an adapter and write
tests. They cannot infer undocumented control packets safely from a product
name. Give either agent the same evidence and constraints described below.

## Safety and privacy

- Work only with a device that you own or are authorized to test.
- Close the vendor application so it does not compete for the BLE connection.
- Perform initial tests with an empty belt and keep the physical stop control
  within reach.
- Start with discovery and read-only telemetry. Do not send start, speed, mode
  or configuration commands until every byte and expected response has been
  verified.
- Never restore start or speed automatically after reconnecting.
- Before sharing logs, remove CoreBluetooth identifiers, personal device names,
  user names, local paths and exercise history that you do not want to publish.
- Commit only the minimum packet bytes needed for deterministic test fixtures.

## Determine the protocol family

Collect the advertised services and complete GATT profile before changing
production code.

| Observed interface | Interpretation |
| --- | --- |
| `FE00` or `FEE7` with `FE01` and `FE02` | Possibly compatible with the existing legacy KingSmith transport |
| Fitness Machine Service `1826` | FTMS device; FTMS is not implemented and needs a separate adapter |
| Any other service layout | Custom protocol; document it and implement a separate adapter |

The current implementation is not profile-driven. It recognizes the legacy
service and characteristic layout directly, and its frame assembler accepts
only the verified `A2` and `A6` response families. Do not add a device name to
the scanner and call that complete support.

## Collect read-only evidence

1. Build and run the current application.
2. In **Options**, click **Show BLE diagnostics** (German: **Optionen → BLE-Diagnose anzeigen**),
   then copy the diagnostic report.
3. Record the exact manufacturer, model and firmware version.
4. Record advertised service UUIDs and every GATT characteristic UUID with its
   properties (`read`, `write`, `writeWithoutResponse`, `notify`, `indicate`).
5. Subscribe only to characteristics already documented or observed as update
   channels. Operate the device with its physical controls and record incoming
   values without sending commands from the application.
6. Label each capture with one controlled event, for example `idle`,
   `manual start`, `speed 1.0 km/h`, `speed 1.1 km/h` or `stop`.
7. Repeat events to distinguish command fields from counters, checksums and
   unrelated changing values.

The normal device list intentionally filters unrelated BLE devices. If a new
device is not shown, ask the coding agent for a temporary diagnostic-only scan
that displays its advertisement and GATT profile without enabling writes. Do
not merge an unrestricted scanner into the release application.

## Prepare evidence for the coding agent

Open the repository root in Claude Code, Codex or another coding agent. Provide:

- the exact model and firmware version
- a redacted advertisement and full GATT profile
- redacted raw packet captures with one event per label
- the observed speed range, modes and units
- independently verified request/response pairs for any proposed command
- a clear list of features that must remain unsupported for now

Store temporary captures under `tmp/` or attach them directly to the task. The
directory is ignored by Git. Do not place an unredacted diagnostic report in a
tracked fixture or documentation file.

## Prompt for discovery and telemetry

The following prompt works for both Claude and Codex:

> Work in this repository and add read-only support for `<manufacturer and
> model>` without changing current SF-2310 behavior. First inspect the existing
> implementation and the attached redacted advertisement, GATT profile and
> packet captures. Determine whether the device uses the existing legacy
> KingSmith transport, FTMS or a different protocol, and explain the evidence.
> Do not invent or transmit control packets. Add deterministic parser and frame
> tests from the supplied fixtures, then implement discovery and telemetry with
> the smallest compatible design. Keep unknown frames visible in diagnostics.
> Run the relevant package tests and release build. Report unverified behavior
> separately from implemented support.

Ask the agent to stop after the analysis if the captures do not establish frame
boundaries, checksums, units or field semantics.

## Prompt for a verified control

Add controls separately, one verified operation at a time:

> Add only the verified `<stop, mode or speed>` command from the supplied
> request/response capture. Preserve command pacing and status confirmation.
> Never replay a motion command after reconnecting. Reject values outside the
> verified device range. Add exact command-byte tests and response-confirmation
> tests before exposing the operation in the UI. Do not modify commands that
> are not covered by the supplied evidence.

Verify stop before start or speed control. A vendor application's audible tone
is useful evidence but is not a substitute for a parsed state response.

## Implementation map

### Legacy KingSmith-compatible devices

- Candidate filtering, service discovery and characteristic mapping live in
  `Sources/WalkingPadMac/Services/WalkingPadBluetoothManager.swift`.
- Frame boundaries belong in
  `Sources/WalkingPadCore/WalkingPadFrameAssembler.swift`.
- Status/profile parsing and exact command construction belong in
  `Sources/WalkingPadCore/WalkingPadProtocol.swift`.
- Exact packet fixtures and checksum/parser tests belong in
  `Tests/WalkingPadCoreTests/WalkingPadProtocolTests.swift`.

Keep transport compatibility separate from marketing names. Add a new frame
variant only after its length, terminator and checksum are proven.

### FTMS or a custom protocol

Do not force FTMS or unrelated packets into `WalkingPadCommand` or the
`FE01`/`FE02` path. Introduce a protocol adapter with explicit capabilities such
as telemetry, start/stop, speed range and supported modes. Keep the existing
legacy adapter unchanged. This is an architectural change and should be
reviewed before motion controls are enabled.

## Required validation

A device contribution is complete only when:

- Existing SF-2310 tests still pass unchanged.
- Every new parser and command has deterministic byte-level tests.
- Fragmented and combined frames are tested where applicable.
- Invalid lengths, checksums and out-of-range values are rejected.
- Read-only telemetry works before motion controls are enabled.
- Stop is verified before start or speed control.
- Disconnect/reconnect never restarts the belt or restores an old speed.
- Unknown packets remain available in diagnostics.
- New visible labels and errors are translated in all seven supported languages;
  technical UUIDs, packet bytes and persisted preference keys remain unchanged.
- `swift test` passes.
- `./scripts/build-app.sh` produces a valid application bundle.
- Documentation names the tested model and firmware, supported features and
  known limitations.

## Pull request evidence

Include the following in a contribution:

- tested model and firmware version
- redacted advertisement and GATT profile
- source or capture provenance for each supported command
- minimal, redacted packet fixtures
- exact test and build results
- features intentionally left unsupported
