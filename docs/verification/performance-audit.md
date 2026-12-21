# Performance audit (Instruments pass, 2026-12)

This note answers: how fast does Ivy start, what does it cost while idle, how much memory does it hold, does it
leak, and how quickly does push-to-talk answer? Every number below comes from a run on one Mac. Where a run was
cut short or the way it was collected wasn't written down, the note says so.

Machine: Mac16,12 (Apple M4, 16 GB), macOS 27.3. One machine, one owner's settings: none of this is a benchmark.

## Results

| What | Result | Build and method | Caveats |
|---|---|---|---|
| Launch to first frame | 279, 264, 272, 272, 276, 261 ms (median 272 ms, 6 runs) | Release build, before UI v2 | How the first frame was timed was not recorded with the numbers |
| Idle CPU before the fix | ≈3.5% | Release build, before UI v2 | One sample. Cause: the companion's timeline redrew about 500 frames a minute while idle |
| Idle CPU after the fix, run 1 | 0.28–0.30% average over minutes 1–5 | Release build of `dc9bd06`, 2026-12-21 from 08:10. CPU seconds used (`ps`) over wall time, sampled each minute | From minute 6 the owner used Ivy (a voice session), so only minutes 1–5 count |
| Idle CPU after the fix, run 2 | 0.25–0.33% average over minutes 1–6 | Same build, relaunched, 2026-12-21 from 08:49, same method | From minute 7 the owner used Ivy, so only minutes 1–6 count |
| Companion redraws while idle | About 30–70 frames a minute, down from about 500 | UI v2 slice 6 (`20d1f8d`) | Counted while fixing the idle redraw |
| Memory footprint | 91 MB and 143 MB at the start of the two idle runs; 223 MB at the end of run 2 (after use); 195 MB after voice use in an earlier run | `footprint` | The one-hour idle memory run has not been done |
| Leaks | 443 `ListenerBinding` / `ParameterListenerBinding` objects, 28 KB, all inside Apple's audio frameworks | Leaks instrument, after voice use | None in Ivy's code. Not re-checked on UI v2 |
| Push-to-talk latency | Connect median 237 ms; setup acknowledged median 817 ms; first reply audio 689, 744 and 1,716 ms (median 744 ms, 3 replies) | Owner's push-to-talk run with Ivy's DEBUG timing log; microphone at 44.1 kHz mono, voice processing off | DEBUG-only metrics, logged only for replies that finish draining; 3 replies is a small sample |

The target for idle CPU was 0.5%. Both clean windows after the fix are under it; the run before the fix was not.

## Not measured yet

- The one-hour idle memory run, with Ivy left untouched.
- Leaks and footprint on the UI v2 build after a long session.
- Any second machine, Intel Macs, or macOS 14 and 15.
