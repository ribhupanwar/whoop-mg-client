# What the band reports about walking, running and cadence

15 December 2026 · PR #641 · Offline reference analysis and a private V18 replay

## Finding

The reference firmware reads a **step activity class** from its motion sensor. In the TDK register map, 0 means unknown, 1 means walk and 2 means run. Unknown does not establish rest. The class describes a step classification. Neither a single walk code nor a run code identifies the sport of an entire session.

The adjacent cadence value describes a time interval. In the two reference profiles traced here the expected conversion for a valid, current value is **12,000 divided by the raw byte** in steps per minute. The byte can stay nonzero across long runs of records with unchanged step count and unknown class. Even a recent packet can carry an old or otherwise uninformative cadence value.

The [detected workout submission](WHOOP_IOS_DETECTED_AND_USER_ACTIVITY_SUBMISSIONS_20261215.md) uses a different field. Its initial sport ID of −1, the motion sensor's unknown code 0 and the processing feature case 9 have distinct meanings.

## Evidence from the pinned executable

The audit accepts the original Maverick 50.41.1.0 ZBIN or the matching expanded image. It checks the size and SHA-256 of each supplied representation, the applicable payload length and CRC fields, and the gzip boundary on the compressed path. The 1,734,960-byte expanded image has SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`. Integrity checks establish reference identity only. All locations below are file offsets. The 0x49000 bias resolves static flash literals.

The [earlier acquisition trace](https://github.com/ribhupanwar/whoop-mg-client/blob/98b7ea30216c9445ffafdad5d165490ac1d655ad/docs/research/FIRMWARE_GAIT_PRODUCER_TRACE_20261214.md) identified the gait register path. This batch rechecks the selected instructions and resolves the rate ambiguity for two firmware profiles.

| File offset | Observed operation |
| --- | --- |
| `0x1bfd2–0x1bfdc` | A zero argument selects code 2 and a nonzero argument selects 4. The diagnostic path names the choices baseline and boosted. |
| `0x1d264–0x1d278`, `0x1d408` | The function accepts 2 and 4 and selects profile rows 0 and 1 respectively. |
| `0x1cdd0`, `0x1d2c8–0x1d2d0` | Initialization points at the first row. The rate change path uses the same table at `0xbb4c6` with a six-byte stride. The first bytes are 2 and 4. |
| `0x1cac4`, `0x79a66–0x79a92` | The first byte is passed to the frequency helper. The code reads the register and replaces the low three bits. |
| `0x79a98–0x79aba`, `0x1d320–0x1d36a` | Readback masks the low three bits. Both the request and the applied-rate diagnostics index the halfword table at `0xbb4ba`. Codes 2 and 4 map to 100 and 400 Hz. |
| `0x1c5e0`, `0x1c5ea`, `0x79b44–0x79b50` | The cadence and class readers select 0x9F and 0xA0 through the same indirect reader. The returned bytes are packed at offsets 2 and 3. |
| `0x4c060–0x4c066`, `0x4ec3c–0x4ec4e` | The acquisition substructure starts at 0x1540 + 0x14. On success a word is copied at +0x4be, placing the two bytes at context +0x1a14 and +0x1a15. |
| `0x4f35c–0x4f378`, `0x4f4fa` | R18 zero-extends the period into inner bytes 51–52. Inner byte 55 receives the class, with 0xff on the invalid path for values above 2. |
| `0x68b62–0x68b6c` | R22 tag 6 separately copies class to body +4 and period to body +159. This is a reference layout. No live R22 emission is claimed. |

## Rate interpretation

[TDK AN-000478, pages 23 and 25](https://invensense.tdk.com/wp-content/uploads/2024/07/AN-000478_ICM-45605-ICM-45686-User-Guide.pdf#page=23) gives the class vocabulary and expresses the cadence period in quarter-samples. Section 4.3.1.1 maps **both** 100 and 400 Hz eDMP profiles to a 50 Hz pedometer. These are different rates from the raw motion stream. The 25 Hz profile is an exception in the manufacturer table and is outside the two traced profiles.

For raw value r, the step interval in seconds is r / (4 × 50). Taking the reciprocal and multiplying by 60 gives 12,000 / r steps per minute. The [TDK driver at a pinned revision](https://github.com/tdk-invn-oss/motion.arduino.ICM45686/blob/9abfe2e112f0d219c293e8960e76ece882bbaebf/src/ICM45686.cpp) corroborates the direction of the conversion in getPedometer. A value of 100 gives 120 steps/min and 150 gives 80 steps/min under these assumptions. A zero period does not yield a rate.

## Private replay and limits

Run these checks at the repository root with the user-owned files kept outside the checkout.

```sh
python -m tools.research.verify_maverick_gait "$REFERENCE_ZBIN"
python -m tools.research.verify_maverick_gait "$EXPANDED_IMAGE"
python -m tools.research.replay_v18_gait "$PRIVATE_V18_ZIP"
python -m unittest discover -s tests -p 'test_maverick_gait_research.py'
```

The private replay reads decoded JSONL from direct v18/ members. It compares endpoint periods with changes in the exported primary step counter. The export does not provide the override marker or alternate counter needed to distinguish hardware and software counts. Rows must be adjacent in both second and record index. Gaps, file boundaries, counter decreases, code transitions and zero periods break comparison blocks. Within a block, zero step deltas remain included. Each window length uses nonoverlapping blocks and drops incomplete tails. The 5- and 10-second analyses reuse records and should not be pooled.

On the retained night exports the reciprocal conversion agreed more closely with counter deltas on average in both walk-code comparisons. Unknown-code records retained identical nonzero periods with no step increase. Run codes supplied no complete comparison block. An independent array-based replay reproduced the summary. These are consistency tests on related sensor outputs. They provide no labeled workout accuracy, no direct observation of the active firmware profile and no proof that a nonzero value is fresh. Personal results remain outside the repository.

## Impact on STRAP

In [V18Record.swift](../../ios/Strap/Protocol/V18Record.swift) the decoder reads inner byte 51 as stepCadence. [NativeSensorSnapshot.swift](../../ios/Strap/Analysis/NativeSensorSnapshot.swift) range-checks that value and forwards it under stepCadenceSPM. Its age and contact checks apply to the sample. They cannot prove that the pedometer has produced a new cadence. Preserve raw values and require separate evidence of current steps and a qualified profile before using a derived cadence for activity recognition.

A rerun of the [reference dispatch scan](https://github.com/ribhupanwar/whoop-mg-client/blob/98b7ea30216c9445ffafdad5d165490ac1d655ad/tools/firmware_dispatch_batch.py) did not qualify additional R19, R24, R25 or R28 general-sport writers. The scan has bounded recognizers. It cannot exclude a different path. The general sport producer and installed 50.44.1.0 equivalence remain unresolved. No production logic, historical step totals or band settings changed.
