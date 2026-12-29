# Animal Hospital shift loop plan

Status: implementing. Scope: finite patient shifts, waiting patience, walkouts, end-of-shift report, and starting the next shift. Anomaly screening, economy, sanity, and hazards are later milestones.

## Reference-game research

- Shifts are defined by a designated patient count and complete when that group has been handled.
- Shift 1 is a two-patient tutorial with no anomalies; later shifts introduce regular patients, story characters, anomalies, and hazards.
- Waiting patients have a patience timer and leave if not checked in, losing their potential reward.
- The end-of-shift report shows patients treated, visitors admitted, anomalies prevented, and animal deaths, followed by a performance grade and payout.
- Later systems include anomaly screening at reception, sanity, random events, upgrades, and shops.

The Loomis demo has the reception workflow, five wards, diagnosis/treatment, recovery, death, multiple patients, and medicine vending. It lacks the shift framing: finite patient counts, impatience, terminal accounting, a report, and restarting at a higher shift.

## Shift-loop v1

### Shift state

In `apps/animal-hospital/project/scripts/main.luau`:

- `shift_number`, starting at 1
- `shift_target`, from a schedule table (2, 3, 4, 5, then 5)
- `shift_spawned`, `shift_resolved`
- `shift_treated`, `shift_walked_out`, `shift_died`
- `shift_phase`: active, report, or transition
- `counter_patient`, the patient currently walking to/waiting at/served from the counter
- `next_arrival_tick`, for a short cooldown between counter patients

All clinical/recovery state remains per patient. A patient's terminal outcome is recorded once through a single `finish_patient(patient, outcome)` path.

### Patient lifecycle

1. Shift starts: spawn patient 1 and walk to the counter.
2. Patient reaches the counter and starts a visible patience countdown.
3. The next patient is spawned after the counter becomes free (served or walked out) and a short cooldown.
4. Walked-out patient:
   - stops counting down at the counter,
   - walks back to the entrance and despawns,
   - increments `shift_walked_out`,
   - clears stale reception flow state (forms/label/held label) so it cannot be handed to the next patient.
5. Died patient increments `shift_died` once and despawns as already implemented.
6. Treated patient increments `shift_treated` when the 60 second recovery timer completes and then walks home.
7. Shift report appears once all scheduled patients have been spawned and all have reached a terminal outcome and left.

Patience starts when the patient reaches the counter, not while walking in. Initial patience is 75 seconds and is displayed in the crosshair prompt plus a compact HUD countdown while someone is waiting at reception.

### Shift report

A dedicated 2D HUD overlay authored into `hospital.scene`:

- Dimmed/full-width mobile-safe panel
- Title `SHIFT N COMPLETE`
- Rows: Patients treated, Walked out, Died
- `START NEXT SHIFT` button (`ui.Button`), handled through the existing `ui.press`/`ui.click` script event path

The report is hidden during play. It appears at shift end and blocks gameplay input under the modal. Starting the next shift clears report, resets reception/ward state, increments the shift number, applies the next patient count, and spawns the first patient. The player is left where they are; patients still use the normal entrance route.

### Counters and invariants

At report time:

- `shift_treated + shift_walked_out + shift_died == shift_target`
- Every patient contributed exactly one terminal outcome.
- Ward screens are reset for the new shift; walls show `AWAITING DIAGNOSIS`, computers show `WAITING FOR SAMPLE`, DNA displays show `0%`.

### Later milestones

1. Anomaly screening at the reception shutter; add `anomalies rejected` to the report.
2. Shift grades and payouts.
3. Medicine inventory/shop and paid vending.
4. Sanity, hazards, and emergency events.

## Acceptance checks

- Shift 1 spawns Melty, then Solid after Melty is served or walks out.
- Ignoring a patient at the counter makes them leave and increments Walked out.
- Correct treatment increments Treated at recovery completion.
- Wrong medicine increments Died once.
- Shift report appears only after all target patients are resolved and gone.
- Start Next Shift resets UI/state, increments shift number, and starts the next patient count.
- Works in standalone and editor Play because all behavior and report entities are authored project data plus Luau.
