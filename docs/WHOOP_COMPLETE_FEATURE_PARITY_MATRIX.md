# STRAP feature parity matrix

Reference target: WHOOP iOS 5.81.0 with WHOOP 5.0 and MG. STRAP source audit began at `b1eb2f764b3714881b7483b6bd8e728e72dfe99c` on `main`. The public pages describe product behavior and eligibility across releases. The App Store release history identifies 5.81.0. Individual screenshots, feature flags, progressive rollouts and regional variants require separate version evidence. [App Store release history](https://apps.apple.com/us/app/whoop/id933944389) · [Reference inventory](WHOOP_UI_REFERENCE_INVENTORY.md)

## Reading the matrix

| Dimension | Codes |
| --- | --- |
| Reference | A short key below identifies the URL and version scope for each row. `—` marks a STRAP-specific capability. |
| Visual | **U** = unmeasured, **V** = visual mismatch or intentional presentation difference confirmed in source, **R** = reference unavailable for the relevant screen or state. **R** includes cases where only a feature description exists. |
| Functional | **F** = fully implemented for the listed STRAP workflow according to source inspection, **P** = partially implemented, **M** = missing. **H** = hardware validation required, **A** = algorithm research required. A row may carry both a functional status and a dependency. |
| Evidence | **S** = source route or behavior inspected, **T** = named automated test source located, **D** = documentation evidence. Test source establishes coverage intent. Check results belong to the exact evaluated commit and runner. |
| Measurement | Geometry deviation, SSIM and ΔE2000 are unmeasured for every row. No normalized, version-matched reference/app pairs or approved STRAP baselines were available for this audit. Archived screenshot file dimensions are documented separately. |

## Reference keys

Support pages and product articles below are public descriptions. Their installed app build is unknown unless the row explicitly cites App Store release history for the version. Eligibility depends on hardware, membership, opt-in, region and data coverage. [Membership features](https://support.whoop.com/s/article/Membership-Features-Benefits?language=en_US)

| Key | Source, version and scope |
| --- | --- |
| NAV | Public 2026 iOS navigation and mobile/web feature documentation, exact app build unspecified. [Navigating the WHOOP app](https://support.whoop.com/s/article/Navigating-the-WHOOP-Mobile-App?language=en_US) |
| HOME | Public customizable dashboard overview, exact app build unspecified. [WHOOP Home](https://www.whoop.com/us/en/thelocker/the-all-new-whoop-home-screen/) |
| PIX | Public screenshot sample, exact app build and regional variant unknown. [Pixlpin](https://pixlpin.com/apps/whoop) |
| ARC | Historical issue #83 screenshot inventory dated November 2026, exact app build unspecified. Local delivery does not include those user captures. [Reference inventory](WHOOP_UI_REFERENCE_INVENTORY.md) |
| SET | Official guide covers 5.0 and MG setup despite the URL slug, exact app build unspecified. [Setting up your WHOOP](https://support.whoop.com/s/article/Setting-Up-Your-WHOOP-4-0?language=en_US) |
| LINK | Public connection troubleshooting, exact app build unspecified. [Troubleshooting](https://support.whoop.com/s/article/WHOOP-Troubleshooting-101) |
| BAT | Public 5.0/MG pack, charger and status behavior, exact app build unspecified. [Battery pack and charging](https://support.whoop.com/s/article/Battery-Pack-and-Charging-Common-Questions?language=en_US) |
| SLP | Public current sleep scores, analysis and planner, exact app build unspecified. [WHOOP Sleep](https://support.whoop.com/s/article/WHOOP-Sleep?language=en_US) |
| ACT | Public automatic detection, editing, wake confirmation and manual activities, exact app build unspecified. [Activity and Sleep Detection](https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection) |
| RS | Public strain and recovery detail screens, exact app build unspecified. [Strain and Recovery Details Screens](https://support.whoop.com/s/article/Strain-and-Recovery-Details-Screens) · [WHOOP Strain](https://support.whoop.com/s/article/WHOOP-Strain) |
| HLTH | Public vitals and eligible health features, exact app build unspecified. [WHOOP Basics](https://support.whoop.com/s/article/WHOOP-Basics?language=en_US) · [Membership features](https://support.whoop.com/s/article/Membership-Features-Benefits?language=en_US) |
| STR | Public stress score and breathwork, exact app build unspecified. [Stress Monitor](https://support.whoop.com/s/article/Get-to-Know-the-Stress-Monitor?language=en_US) |
| AGE | Public contributors, Healthspan and eligibility, exact app build unspecified. [WHOOP Age and Pace of Aging](https://support.whoop.com/s/article/Healthspan-WHOOP-Age-Pace-of-Aging-Guide?language=en_US) |
| MG | Public WHOOP MG and eligible-region features, exact app build unspecified. [WHOOP MG](https://support.whoop.com/s/article/Unlock-New-with-WHOOP-MG?language=en_US) · [ECG instructions](https://support.whoop.com/s/article/WHOOP-ECG-Instructions-for-Use?language=en_US) · [Blood Pressure Insights](https://support.whoop.com/s/article/WHOOP-Life-Blood-Pressure-Insights) |
| VO2 | Public 5.0/MG weekly estimation and ranges, exact app build unspecified. [VO₂ Max](https://support.whoop.com/s/article/VO2-Max?language=en_US) |
| TREN | Public weekly, monthly and six-month trend windows and retirement of historical monthly/weekly assessments, exact app build unspecified. [Viewing Trends](https://support.whoop.com/s/article/Viewing-Trends) |
| PLAN | Public weekly goals and schedule, exact app build unspecified. [Weekly Plan](https://support.whoop.com/s/article/Weekly-Plan?language=en_US) |
| JRN | Public behavior tracking, comparisons and insights, exact app build unspecified. [Journal](https://support.whoop.com/s/article/WHOOP-Journal-Overview?language=en_US) · [Recovery Impacts](https://support.whoop.com/s/article/Recovery-Insights?language=en_US) |
| AI | Public coaching behavior, exact app build unspecified. [WHOOP Coach](https://support.whoop.com/s/article/How-to-Use-the-AI-Powered-WHOOP-Coach) |
| WOM | Public opt-in cycle and pregnancy features, exact app build unspecified. [Menstrual Cycle Insights](https://support.whoop.com/s/article/Menstrual-Cycle-Coaching) · [Pregnancy Insights](https://support.whoop.com/s/article/Pregnancy-Coaching?language=en_US) |
| CYCLE | Public daily-cycle, timezone and Merge Sleep behavior, exact app build unspecified. [WHOOP Cycles](https://support.whoop.com/s/article/WHOOP-Cycles?language=en_US) |
| CAL | Public eligibility and calibration milestones, exact app build unspecified. [Calibration Timeline](https://support.whoop.com/s/article/Calibration-Timeline?language=en_US) |
| NEW | Public 2026 features including Community, Journal, Coach, strength, health records and training, exact app build unspecified. [2026 feature overview](https://www.whoop.com/us/en/thelocker/2026-whats-new/) |
| FUT | December 2026 forward-looking product announcement. MotionTrace is described for the 2027 roadmap. [Coming next](https://www.whoop.com/mc/en/thelocker/coming-next-2027/) |
| LAB | Public lab panels and result follow-up, exact app build unspecified. [Advanced Labs](https://support.whoop.com/s/article/Advanced-Labs) |

## Onboarding, connection and device status

CoreBluetooth controls authorization and any system pairing dialog. STRAP can observe transport, service callbacks, characteristic readiness, its own persisted association, protocol acknowledgments and encrypted characteristic behavior where available. A transport callback alone does not establish a system bond or data readiness. The target device model and firmware must accompany each hardware result. [STRAP device-control evidence](engineering/whoop-mg-device-control-verification.md) · [Prior field validation](research/WHOOP_BLE_FIELD_VALIDATION.md)

| Feature | Ref and WHOOP behavior | STRAP screen / nested path | Visual | Functional | Dependencies, evidence and remaining work |
| --- | --- | --- | --- | --- | --- |
| First launch | SET, PIX · Welcome, setup and permission guidance | `StrapApp` → optional welcome and native pairing handoff, or Home → device control | U | P H | S. The welcome supports local-first setup and deferral. Validate first installation with no prior association and with restored local data. |
| Bluetooth permissions | SET, LINK · OS authorization and recovery | Pairing and device status · denied / powered off / unsupported | R | F H | S · `BandLink` maps manager state. Check first prompt, denial, repeat launch and recovery through Settings on iPhone. |
| Discovery and device selection | SET, PIX · Blue LED guide, scan, choose band | `PairDeviceView` · pairing guide, nearby devices, scan retry | U | F H | S/T · `BandDiscoveryTests`. Check two similar names, empty discovery, weak signals and actual LED timing. |
| Connecting | SET · Progress while establishing Bluetooth link | Pairing sheet and device status | R | F H | S · connecting and reconnect attempt states. Check sustained transitional state and cancel behavior against callbacks. |
| Service discovery | SET, LINK · Setup continues after transport | `BandLink` callbacks → service discovery and preparing data notifications in pairing/device presentation | R | F H | S/T · `BandConnectionStateMachineTests`. Verify service subscription success, missing services and firmware denial. |
| Authenticating / bonding | SET, LINK · Native pairing where requested | `PairDeviceView`, system prompt, `BandLink` encrypted characteristic / handshake evidence | R | P H | S/T · `BandConnectionStateMachineTests`. Trace OS prompt and both successful and rejected paths. OS bond state can be unavailable. |
| Connected before readiness | SET, LINK · Connection display and data readiness | Device / pairing progress plus `BandLink` HELLO exchange | R | P H | S/T · delayed and fragmented HELLO tests. Confirm data access separately on 50.43.x firmware. |
| Ready / connection confirmation | SET · Returns to app after setup | Pairing confirmation, Home header and device status | R | F H | S/T · matching HELLO acknowledgment and notification readiness. Verify activity/telemetry can begin on target firmware. |
| Failed authentication / pairing | LINK · Error and retry guidance | Pairing flow, `BandStatus.failed`, diagnostics detail | R | P H | S/T. Reproduce rejected OS pairing, missing ACK and link timeout on a test device. |
| Reconnection | LINK · Reconnects preferred band when available | Home/device, `ConnectionSyncView`, `ReconnectBackoffPolicy` | R | F H | S/T · `BandLinkReconnectTests`. Verify process and phone restart, brief disconnect and background/foreground behavior. |
| Out of range / return | LINK · Connection warning and reconnect | Home and device disconnected/reconnecting states | R | P H | S/T · reconnect and same-name tests. RF loss cause can be unknown. Exercise walking out of range and returning. |
| Bluetooth disabled and enabled | LINK · Connectivity unavailable until enabled | Home, Pair Device, Device Settings | U | F H | S/T. Exercise Control Center and full Settings toggles separately. |
| Known device and search for another | SET, LINK · Device management / pair a device | More → Device Settings → pair / search / explicit unpair confirmation | R | F H | S/T · association and identity tests. Confirm existing preferred identity survives opening and cancelling search. Use a test device for explicit unpair. |
| Hardware settings and model info | NAV, MG · Device settings and identifiers | Home device sheet, More → Device Settings, regulatory labels | R | F H | S · Device Information Service and protocol metadata. Verify firmware/hardware/model source and unavailable presentation. |
| Battery icon and percentage | BAT, ARC · Status in header and device view | Home header and shared Device Settings | U | F H | S/T · `NativeBandUtilizationTests` verifies status decoder. Time-bounded presentation distinguishes current, last-read and unavailable states. |
| Battery warning | BAT · Low charge indicator | Home and Device Settings status | R | P H | S · visual threshold exists. Validate real and stale charge states separately. Confirm whether the current build issues a low-battery notification. |
| Charging indicator and motion | BAT · Charging and pack handling | Home / Device Settings, band status telemetry | R | P H | S/T · charging data comes from protocol status or validated events. Verify on corrected orientation, attached but idle, removal and reconnect after charge. |
| Battery pack attachment / removal | BAT · Attachment and charge reporting | `BandLink.batteryPackAttached`, device status surfaces | R | P H | S/T · pack attachment has separate event evidence. Verify events on the user's actual power pack and firmware. |
| On / off wrist | BAT, HLTH · Worn state and sensor behavior | Device Settings and diagnostics | R | F H | S/T · wrist-contact decoder and artifact cases. Verify transitions while worn, removed, on a table and charging. |
| Last successful sync | LINK, NAV · Historical upload and last update | Device Settings, `ConnectionSyncView`, Home refresh | R | F H | S · inspect committed sync date after transfer and after interruption. |
| Sync progress and interruption | LINK, NAV · Background and live progress | `HistorySyncCard`, `ConnectionSyncView`, Home refresh states | R | P H | S/T · `HealthChartReadingsTests`, `HistoricalCaptureRecoveryTests`. Check transfer, persistence, analysis, error, exact resume and live responsiveness. |
| Haptic alarms | SLP, NAV · Wake schedule and physical vibration | More → Band Alarms → day editor; Sleep Planner → schedule | R | P H | S/T · `WakeAlarmTests`, `BandHapticsTests`. Verify schedule latching, time zones, vibration and recovery from disconnect. |
| Notifications | NAV · Reminders and alerts | More → Notifications · authorization and time controls | R | P H | S · iOS scheduling. Verify denied permissions, focus modes and each supported alert. |

## Home, Sleep and daily health

Sleep presentation uses the app’s canonical recorded session and its existing provisional workflow. Exact duration, confirmed vs estimated score, missing stage coverage, manual edits and history reconciliation are separate data concerns. Public examples identify the screen organization. Measured equivalence requires a common, synthetic or approved fixture. [WHOOP Sleep](https://support.whoop.com/s/article/WHOOP-Sleep?language=en_US) · [STRAP Sleep tests](../ios/StrapTests)

| Feature | Ref and WHOOP behavior | STRAP screen / nested path | Visual | Functional | Dependencies, evidence and remaining work |
| --- | --- | --- | --- | --- | --- |
| Home and date navigation | HOME, ARC · Day selection, customizable dashboard | `HomeView` · day control and dashboard customization sheet | U | F | S/T · `HomeScoreRingTests`. Verify multiple day offsets, local midnight and current date return. |
| Sleep, Recovery, Strain rings | HOME, ARC · Three daily scores and drill-down | Home and compact-scrolled scores → Sleep / Recovery / Strain | U | F | S/T · `HomeScoreRingTests`. Score sources are existing STRAP metrics. Verify empty, provisional, high/low values and disclosure. |
| Today's Activities | HOME, ARC, ACT · List, add, start and review | Home sections → manual logger, detected activity edit, live session | U | F H | S/T · manual and detected records. Exercise long lists, mixed sources and editing. |
| Daily insights | HOME, NAV · Daily readings and guidance | Home → `DailyInsightsView`, linked Recovery / Strain / Journal | R | P | S. Current summaries use available local inputs. Compare insight content and date handling when verified examples are available. |
| Sleep Performance and score ring | SLP, ARC · Score with contributing measures | Home Sleep ring → `SleepAnalysisView` saved/estimated score ring and component cards | U | P A | S/T · `SleepPerformanceSPC2Tests` covers independent candidate logic. Verify provisional label and final score boundary against retained local tests. |
| Immediate sleep duration beside moon | SLP, ARC · Last night summary | Home sleep card and `SleepAnalysisView` nightly summary | U | F | S/T · lifecycle and sleep band-state independence tests. Verify duration arrives with provisional session and local edits survive sync. |
| Bedtime, wake, time in bed | SLP, ARC · Night boundaries and duration | Sleep Analysis → latest-night and efficiency cards | U | F | S/T · sleep session and manual correction tests. Verify timezone, second sleep segment and cross-midnight render. |
| Awake, Light, Deep/SWS, REM | SLP, ARC · Night timeline with stage lanes and durations | Sleep Analysis → interactive stage timeline with exact stage intervals and an unclassified lane | U | F A | S/T · `SleepStageDisplayTests`. Validate stage ordering, stage gaps and chart selection without changing classification. |
| Stage duration bars and stage percentages | SLP, ARC · Breakdown per stage | Sleep Analysis → stage bars, durations and percentage denominator | U | F A | S/T · rounding and no-data coverage. Record denominator and preserve unclassified duration explicitly. |
| Unclassified sleep | SLP, ARC · Stage display depends on available source data | Sleep Analysis → insufficient-data state and unclassified segment | R | F | S/T · `SleepStageDisplayTests`. Verify unclassified time retains elapsed duration and remains distinct from Awake. |
| Restorative sleep | SLP, ARC · Deep plus REM and trends | Sleep Analysis → stage panel and weekly trends | U | P A | S/T · measured stage time can contribute. Compare typical range and empty/partial states against adequate reference and history coverage. |
| Sleep disturbances | SLP, ARC · Wake events and efficiency timeline | Sleep Analysis → latest night, movement bouts and efficiency | U | P A | S/T · bathroom continuity and stage-evidence tests. Movement bouts are explicitly distinguished from verified awakenings. Verify short transitions and wake gaps from saved epochs. |
| Sleep cycles | SLP · Stage progression through the night | Sleep Analysis ordered stage timeline | R | P A | S. Individual stage progression is visible. No verified WHOOP-style cycle segmentation screen or canonical cycle count. |
| Sleep heart rate | SLP, ARC · Overnight HR trace | Sleep Analysis → nightly HR chart with selection and sampled peaks | U | F H | S. Compare against actual in-window readings and inspect trace gaps, peaks and sample labels. |
| Sleep consistency and efficiency | SLP, ARC · Schedule and time-asleep context | Sleep Analysis → consistency, efficiency, weekly panels | U | F A | S/T · nightly bounds and stage coverage. Validate missing-day slots and corrected bounds. |
| Sleep debt, need and stress | SLP, ARC · Need breakdown, debt and sleep stress | Sleep Analysis → need, debt, stress and weekly panels | U | F A | S/T · need and stress test suites. Compare values only using domain-approved comparable inputs. |
| End Sleep / Continue Sleeping | ACT · Wake confirmation and session handling | Home provisional wake and End Sleep; Sleep Analysis confirmation | R | F | S/T · lifecycle, explicit end, interrupted sync and resumption tests. Repeat UI flow with pending data. |
| Cycle rollover and split sleep | CYCLE, ACT · Automatic assignment to a daily cycle and optional sleep merge | Sleep lifecycle and continuity, canonical local sleep bounds and manual correction | R | P A | S/T · wake, lifecycle and split-period test coverage. No dedicated WHOOP Merge Sleep preview identified. Verify sleep crossing midnight, multiple sessions and timezone shifts. |
| Sleep editing and restoration | ACT, SLP · Manual start/end edit and sleep entry actions | Home and Sleep Analysis edit sheets; More → Data Import & Export → Sleep Recovery | R | F | S/T · `SleepBandStateIndependenceTests` and session tests. Verify two-way edits, shorten confirmation, restoration and protected manual records. |
| Sleep Planner and Sleep Coach | SLP, NAV · Bedtime targets and wake schedule | Home / More → `SleepCoachView` · alarm schedule and targets | U | F H | S/T · `SleepCoachTests`, `HomeScoreRingTests`. Physical band alarm requires separate validation. |
| Recovery detail | RS, ARC · Score, inputs, weekly trends and impact callout | Home Recovery → `MetricDetailView` and metric trend destinations | U | F A | S/T · recovery guard, HRV quality and chart test sources. Validate dates, missing inputs and explanatory UI. |
| Strain detail and zones | RS, ARC · Score, HR zone time, steps, calories and strength activity | Home Strain → `MetricDetailView`, activity rows and detail history | U | P A | S/T · `WhoopDerivedStrainTests`. Strength minutes are separate from muscular strain. Validate units and source boundaries. |
| Health Monitor | HLTH, ARC · Current status, vital baselines and metrics | Health → `HealthHubView` vitals-first overview → `HealthView`, detail and diagnostics | U | P H A | S/T · `HealthChartReadingsTests`. Some observations are estimates or candidates. Verify real source, freshness and UI state for each. |
| HRV and resting heart rate | HLTH, RS, ARC · Night measurements and personal ranges | Home dashboard, Health Monitor, Recovery → `MetricHistoryView` | U | F H A | S/T · `HRVWindowEvidenceTests`, `HRVRetransmissionValidityTests`, freeze guards. Verify units and matched overnight sources. |
| Respiratory rate | HLTH, ARC · Nightly respiratory baseline | Health Monitor, Recovery and trends | U | P H A | S/T · RSA estimate and signal gates. Continue separate respiratory evidence review. |
| Blood oxygen / SpO₂ | HLTH, ARC · Nightly oxygen measurement | Health Monitor → vitals and diagnostics | U | P H A | S/T · quality/sentinel evidence in `NativeBandUtilizationTests`. Verify optical calibration with real paired data. |
| Skin temperature | HLTH, ARC · Deviation from personal baseline | Health Monitor → temperature delta and coverage | U | P H A | S/T · sentinel guard and baseline requirement. Verify calibrated observations and prior-night eligibility. |
| Live heart-rate chart | NAV, HLTH · Live trace and BPM | Health Monitor and activity/live session charts | U | F H | S/T · `LiveHeartRateChartTests`, `HealthChartReadingsTests`. Confirm stale/disconnected trace and gap behavior under telemetry load. |
| Stress Monitor and breathwork | STR, ARC · Current score, stress periods and guided sessions | Health → `StressView`, More → Guided Breathing | U | P H A | S/T · `StressLiveContinuityTests` and stress-engine tests. Verify live freshness, missing periods and breathwork function. |
| Healthspan, milestones and coverage | AGE, ARC · Contributors, age and trends | Health and Profile → `HealthspanView` · milestone, method and trend | U | P A | S/T · `HealthspanNavigationTests`, Fitness Age and coverage tests. Reference archive covers locked state only. Capture authorized unlocked workflow to characterize differences. |
| WHOOP Age | AGE · Long-term age estimate | `HealthspanView` · STRAP Fitness Age | V | P A | S/T · `FitnessAgeTests`. Independent metric and input scope. Long-term validation and disclosed provenance remain separate. |
| Pace of Aging | AGE · Rate of age change | `HealthspanView` · pending-validation card | V | M A | S. Validate longitudinal model before any number appears. |
| ECG | MG, HLTH · Eligible on-demand capture and interpretation | Health Hub waveform and Health Monitor diagnostics for passive MG data | V | P H A | S/T · raw shape checks only. Clinical capture, lead quality, interpretation and result history are unavailable. |
| Heart Screener / irregular rhythm | MG, HLTH · Eligible screenings and irregular-rhythm notifications | No equivalent screening or notification workflow located | R | M H A | S/D. Prerequisites include verified signal, independent clinical and regional review, and approved hardware evidence. |
| Blood Pressure Insights | MG, HLTH · Eligible baseline setup and daily trend | Health Hub explicit unavailable state | V | M H A | S/D. No validated source for an estimate. Measure only with verified data and independently reviewed feasibility. |
| Health Records and Advanced Labs | NEW, LAB · Health record context and laboratory results | Apple Health integration for supported types; no equivalent lab ordering or lab-result workflow located | R | M | S/D. Define any local-only record import with user consent and real result provenance. |
| Hormonal insights | WOM, PIX, NEW · Opt-in cycle and pregnancy/postpartum insights | Journal and profile only; no dedicated interpretation or cycle timeline located | R | M A | S/D. Separate consent, data model, opt-in UX, validation and safe scope. |

## Activity, planning, insights and navigation

| Feature | Ref and WHOOP behavior | STRAP screen / nested path | Visual | Functional | Dependencies, evidence and remaining work |
| --- | --- | --- | --- | --- | --- |
| Automatic activity detection | ACT · Detected activity prompts and classification | Home Today's Activities → detected records | U | F H A | S/T · `BandConnectionStateMachineTests` movement/cadence cases. Verify representative training and incidental-motion sessions. |
| Activity editing and manual entry | ACT · Adjust type or time, add manually | Home → activity editor / manual logger; More → manual record history and revisions | R | F | S/T · activity persistence and correction paths. Smoke-test edit, confirmation, revision history and deletion on disposable fixtures. |
| Workout tracking | ACT, RS, NEW · Start activity, live metrics and summary | `GPSRunView`, `LiveSessionView`, Home logger and `TrainView` | U | F H | S/T · `WorkoutRecorderTests`, `WorkoutLiveActivityCoordinatorTests`. Validate permission states, pause/resume, save, discard and tracking. |
| Running routes and maps | NAV, NEW · Route and GPS activity view | `GPSRunView` · map, route toggle, prestart, activity picker and active controls | R | F H | S/T · running and route test sources. Verify actual on-device GPS, route continuity, offline map availability and export. |
| Strength Trainer | HLTH, NEW · Exercise selection, sets, load and workout plans | Activity logger and strength activity totals | R | P H A | S. Workout exercise/set builder and strength-specific telemetry validation remain open. |
| Muscular strain | RS, HLTH · Movement and load contribution | Strain details and strength minutes | R | M H A | S. No canonical muscular strain score located. Requires dedicated evidence, model and protected tests. |
| VO₂ Max | VO2, ARC · Weekly estimation, population ranges and trend | Home dashboard → `MetricHistoryView`, profile inputs | U | P A | S/T · `VO2Tests`. Validate independent estimation and display provenance on matched weekly inputs. |
| Strength exercise progress | NEW, FUT · Exercise volume, personal records and estimated one-rep max | Strength time trend only | R | M A | S/D. Requires logged exercise, load and repetition data. MotionTrace automatic reps and sets remain on the FUT roadmap. |
| Steps and calories | RS, ARC, NEW · Daily totals, dashboard cards and trends | Home dashboard, Strain details, Health history and step Live Activity | U | F H A | S/T · native utilization, step and workout tests. Verify sensor availability, crossing day boundaries and calorie/step provenance. |
| Fitness and long-term trends | TREN, ARC · Weekly, month and six-month windows | `MetricHistoryView` · W/M/6M, metric selector, daily history and learn-more sheet | U | F | S/T · metric timeline and chart tests. Verify true gaps, line/bar treatment and responsive large-history behavior. |
| Chart scrubbing, selection and peak retention | ARC, TREN · Inspect readings at a time or date | Sleep, Health, trends and stress charts | U | P | S/T · multiple chart implementations. Continue shared selection/accessibility across surfaces and benchmark large histories. |
| Journal | JRN, ARC · Record and customize daily responses | Home and More → `JournalView` · today’s notes, behavior picker and daily check-in | U | P | S/T · `JournalStoreTests`. Verify keyboard, larger text and wake-flow entry. Historical record editing and user-defined behaviors remain open. |
| Behavioral impact | JRN · With/without behavior comparisons and detail | Journal behavior comparison with recorded local history | R | P A | S/T · local comparison and persistence. Verify sparse-cohort messaging, ranges, and independent statistical interpretation. |
| Custom Journal and voice | NEW, JRN · Define and log behaviors by voice or text | Journal check-in with configurable built-in questions | R | P | S. Verify question visibility and stored answers. No user-defined behaviors or confirmed voice write flow located. |
| Personalized coaching | AI, NEW · Contextual conversation and insights | STRAP Coach sheet, local coaching and opt-in integrations in settings | R | P | S/T · `AICoachNavigationTests`. Separate local, missing-provider, offline and opt-in paths. |
| Coach memory and interactive charts | AI, NEW · Edit retained context, request custom charts and follow-up queries | STRAP Coach conversation context and AI CORE local evidence | R | P | S. Verify consent and retention behavior. Custom conversational charts and WHOOP-style memory editor remain open. |
| Coaching actions and jet lag | NEW · Chat-based activity edits and timezone-triggered coaching | Existing local activity edit and Sleep Coach routes | R | P | S/D. Add explicit confirmation if independently implementing coaching-driven writes. Location-triggered coaching requires separate opt-in. |
| Weekly plan | PLAN, NAV · Custom goals, schedule and tracked progress | Home Plan sheet; More → Training Plan → `PlanView` | R | P | S. Current weekly template and sleep target leave saved customizable goals and progress tracking open. |
| Strain targets | NAV, RS · Suggested daily and activity strain targets | Home and `GPSRunView` activity target sheet | R | P H A | S. Verify target provenance, start flow and notification behavior with real activity readings. |
| GLP-1 companion | NEW · Optional habit goals and medication logging | Journal and plan routes only | R | M | S/D. Medication-specific support requires consent, defined scope and independent review. |
| Monthly plans and assessments | TREN, NAV · Monthly trends are documented, older Performance Assessments retired | 30-day trends, no dedicated monthly plan workflow located | R | M | S/D. Establish current 5.81.0 behavior before defining a monthly planning requirement. |
| Activity detail provenance and chart time editing | ACT, NEW · Source metadata and chart-based trim | Home → detected activity edit and manual history | R | P | S. Preserve actual detection and editing. Dedicated chart handles and complete source detail remain open. |
| Shared images and Moments | NEW · Activity map export, private moments and optional sharing | Saved route exports and personal records | R | P | S. Verify file export. A shareable summary image and local/private moments remain open. |
| Dashboard personalization | HOME · Reorder and customize metrics | Home → dashboard customization sheet | U | F | S. Verify persistent configuration and hidden/empty metric states. |
| Profile, settings and streak | NAV · Account, settings and activity streak | Home or More → Profile → edit, goals/settings and Day Streak | R | P | S/T · `ProfileTests`. Local profile and streak exist. Membership/account controls are WHOOP-specific. |
| Community / Humans / Teams | NAV, NEW · Groups and shared experiences | Humans → local records, personal streak and plan shortcuts | V | P | S. Social data requires members and consent-based service. No remote leaderboards or groups are shown as available. |
| Calibration journey | CAL · Progressive availability as data accumulates | Healthspan baseline and metric-specific coverage states | R | P A | S/T · coverage/Fitness Age tests. Map real data prerequisites to each feature before additional onboarding guidance. |
| Integrations, widgets, Live Activities | NAV, NEW · External integrations and glanceable views | More → Health Integrations / Widgets; active workout and step surfaces | R | P H | S/T · workout Live Activity and import tests. Verify permissions and available widgets using signed artifacts. |
| Peloton, Zwift, FORM and Natural Cycles | NEW · Account-linked integrations and imported context | Apple Health import / export and existing external file exports | R | M | S/D. Account integrations are distinct from local file exchange and would require explicit consent and provider access. |
| Navigation, refresh, sheets, swipe and haptics | NAV, PIX, ARC · Tab routing, pull-to-refresh and modal interactions | `RootView` tab bar with separate Coach shortcut, Home refresh, system navigation and sheets | U | P | S/T · `HomeScoreRingTests`, `TabResponsivenessTests`, `MoreSettingsLayoutTests`. Capture transitions, check focus, sheet dismissal and Reduce Motion. |

## STRAP capabilities and Apple Watch Elite

These rows track preserved routes and operational prerequisites. Native watch running, packaging and synchronization require evidence separate from the iPhone simulator. [Watch source](../ios/StrapWatch) · [Watch tests](../ios/StrapWatchTests)

| Feature | STRAP screen / nested path | Visual | Functional | Dependencies, evidence and remaining work |
| --- | --- | --- | --- | --- |
| STRAP AI CORE, Accuracy Guardian and Personal Calibration Lab | More → STRAP AI CORE, Settings and distinct calibration/research surfaces | U | F | S. Verify access through More, local evidence and safe mode state. |
| Local AI configuration | Coach provider controls, `HybridAISettingsView`, AI CORE and Settings | U | F | S/T · Coach navigation test source. Verify opt-in and local-first defaults. |
| Windows/Mac BLE Bridge | Research Bridge and diagnostics; desktop tools in repository | U | F H | S. Verify signed iPhone routes, host link and firmware compatibility with an explicitly configured test host. |
| HyperSync diagnostics and hardware details | More → Connection & Sync, Diagnostics & Support, Device Settings | U | F H | S/T · sync recovery tests. Verify stage observability during large sync and hardware behavior. |
| Protocol Decoder V2, raw sensor capture and experimental algorithms | More-linked diagnostics, hardware research, Firmware Lab and algorithm research views | U | F H | S/T · protocol fixture and native utilization tests. Verify advanced routes remain reachable and capture stays explicit. |
| Advanced sleep research | Sleep Analysis disclosures, More → Data Import & Export / sleep recovery, Settings research | U | F | S/T · sleep coverage tests. Confirm normal screen and diagnostic entry points remain available. |
| Data export, import and backup | More → Data Import & Export / Backup & Restore; backup preview and schedules | U | F | S/T · `StrapBackupTests`, `DailyLocalBackupScheduleTests`, `PortableBackupInspectionTests`. Check a disposable backup and restore with existing records. |
| Developer tools | More-linked diagnostics, app information, icon gallery and firmware metadata | U | F | S. Verify guarded export, README links and safe diagnostics availability. |
| Watch Elite standalone workout | `StrapWatchApp` run start, live metrics, route, splits, controls and save | U | F H | S/T · Watch workout/recorder tests. Shared tokens, VoiceOver reading labels and large-text layouts apply to the workout surfaces. Verify HR, pace, cadence, distance, calories and Strain on physical Watch, including phone absence. |
| Watch Elite route navigation | Watch route/splits pages and More → Apple Watch Routes on phone | U | F H | S/T · `WatchEliteNavigationTests`, `GPXRouteParserTests`. Verify direction, permissions, offline route and return to start outdoors. |
| Watch Elite save, resume and phone sync | Watch finish/save/retry; iPhone workout import and `WatchRunLink` | U | F H | S/T · watch run/workout suite. Verify interruption, delivery receipt, durability and duplication prevention after either app restarts. |
| Watch Elite settings and packaging | Watch coach/system preferences, More → Apple Watch Routes, iPhone-only and companion IPA workflows | U | F H | S/T · Xcode project and CI package verification steps. Inspect entitlements and launch published IPA on target devices. |

## UI state validation

The simulator column lists proposed or source-present evidence, with actual outcomes recorded per run. The physical-device column applies to a real phone and band. The user's exact iPhone model, iOS version, text size, display zoom and band firmware were unavailable during the source audit. Run that configuration first once identified, then the smallest supported iPhone layout and a large iPhone layout on the same supported iOS runtime. Include a watchOS build and a physical Apple Watch Elite run where applicable.

| State / interaction | Simulator or synthetic evidence | Real hardware acceptance evidence |
| --- | --- | --- |
| First launch / restore | Brand-new app container, welcome, dismissal, Home, and unchanged saved profile after relaunch | Clean install and Bluetooth authorization on a dedicated phone; restore-backed install preserves association and normal entry |
| Connecting / discovery | Synthetic list with two bands, selected row, empty scan and retry | Real discovery result belongs to intended band; service discovery appears after transport |
| Authenticating / bonding | Presentation fixtures only if supplied by the app test mode; callback ordering has unit coverage | Record native prompt, accept and reject separately, inspect encrypted HR characteristic and handshake. Leave OS bond unknown if unavailable |
| Link established / ready | Assert different copy for transport and readiness in a known fixture when available | Check actual protocol acknowledgment and required service readiness before green state or start of sync |
| Disconnected / out of range | Empty/disconnected fixture and native state-machine test source | Walk out of reliable range and return. Correlate actual link and data activity with the UI |
| Reconnecting | Synthetic attempt labels and existing backoff regression test sources | Interrupt connection, restart app and reboot phone; verify identity, backoff and data readiness recover |
| Bluetooth off / permission denied | Use system-controlled state where simulator supports it, or fixture for copy | Toggle system Bluetooth, exercise denied and allowed authorization, check native Settings recovery |
| Connected / charging / pack change | Use synthetic independent attachment and charge state with known percent | Attach pack with and without confirmed charge, remove it, then reconnect. Verify distinct indicators |
| Low battery / stale / unavailable | Test true low percent, aging cached sample, reconnect with unknown battery | Compare band status event and observed age. Verify disconnected battery isn't represented as current |
| Wrist on / off | Synthetic presentation and decoded-event tests | Check worn, removed, tabletop and charging transitions, and capture real telemetry timestamps |
| Synchronizing / interrupted | Exercise transfer, save and analysis states. Inspect existing recovery and UI update fixture | Interrupt during transfer and after persistence begins. Reopen and verify committed records, duplicate suppression and last successful sync timestamp |
| Loading / empty / partial | Run first-use, full synthetic, no-metric and incomplete-day fixtures, assert missing slots and placeholders | Observe data eligibility on new and established histories |
| Unclassified / provisional sleep | Synthetic mixed-stage and entirely unclassified sessions; verify missing-time distinction and estimated score | Compare capture coverage, manual correction, continuation after a brief wake and final saved duration |
| Offline | Use disconnected fixtures for Home, Profile, Journal, history, Sleep, Plan, Coach and diagnostics | Reopen after airplane mode or no internet; confirm locally available readings and explicit provider limitations |
| Error / recovery | Permission, failed-auth fixture if available, invalid synthetic import and launch with pending restore issue | Verify real failure reporting and recovery within original safety policy |
| Large history | Synthetic multi-month history with sparse readings, measured scroll and gesture workload | Use equivalent retained history locally, compare transfer rate, CPU/footprint and interaction hitches |
| Accessibility / Reduce Motion | VoiceOver order, Dynamic Type, display zoom, safe areas and paired light/dark shots | Confirm with actual device settings and haptics on supported iPhone and Watch |
| Watch standalone and phone delivery | iOS/Watch builds and native Watch suite | Outdoor phone-free run, GPS and HR, pause/resume, save, restart offline, then reconnect and confirm one durable copy |

### Physical handoff checklist

No physical scenario was executed in this workspace. Mark a result only after testing on the target iPhone, band or watch and record date, app commit, iOS/watchOS, band model/firmware, expected transition, observed transition and outcome. Include a redacted diagnostic timestamp or a synthetic reconstruction only. Keep actual sensor captures, identifiers and private screenshots local.

- [ ] Pair a dedicated previously unassociated 5.0 or MG. Observe app permissions, native system prompt, service discovery, authentication, handshake, readiness, battery and a successful synchronization.
- [ ] Reject permission and decline a native prompt in separate runs. Reopen Settings and test recovery, retry and first-launch deferral.
- [ ] With the production paired band, relaunch the app, reboot iPhone, toggle Bluetooth off/on, trigger temporary disconnect, go out of range and return, and move the app to background/foreground. Confirm preference persistence and reconnect backoff.
- [ ] Check discovery against another nearby compatible band. Cancel the search and confirm the preferred device remains unchanged. Use a test band for explicitly authorized unpairing and replacement.
- [ ] Confirm charging, pack removal, wrist state, low battery and aged or disconnected data using corresponding hardware events. Repeat reconnection immediately after charging.
- [ ] Begin a multi-day sync, interrupt during transfer and persistence, check recovery and durable records, then verify subsequent update, live sensor readings and user interaction.
- [ ] Compare the latest saved sleep and a partial night against local source data. Confirm Edit and End Sleep, continuation, exact duration, unclassified time and missing HR samples.
- [ ] Check band alarm latching, time and vibration. Check wearable independent run and post-run iPhone synchronization on the companion IPA.

## Visual and performance evidence

A regression baseline uses the same STRAP build inputs, device model, OS/runtime, scale, locale, clock, appearance, text size, safe area, data fixture and dynamic masks as the candidate capture. Keep proprietary reference images and privately sourced captures outside the repository. For a licensed comparable reference, document crop and point conversion and report SSIM, ΔE2000 and geometry per region. Compare original STRAP baselines and prepare overlay and difference outputs for review. Approval of a changed baseline requires manual review.

`VisualCaptureTests` and the visual regression tooling cover first launch, Home (empty and populated), Sleep (including timeline selection), Recovery, Strain, Health Hub and Monitor, Healthspan, Stress, Device Status, Pair Band, Connection & Sync, Humans, More, Profile, Sleep Planner, Journal and Training Plan. The comparator supports grayscale SSIM, CIEDE2000, changed-pixel count and accessibility frame geometry in points. It can render a heatmap and overlaid image when given both a candidate and a manually approved baseline. The native workflow configures iPhone 17 Pro and iPhone Air fixture captures. [Capture tests](../ios/StrapUITests/VisualCaptureTests.swift) · [Fixture manifest](../tools/visual_regression/fixtures.json) · [Visual workflow](../.github/workflows/visual-regression.yml)

The Linux environment cannot render the iOS app or run Instruments. The November 23 report describes earlier optimization measurements. Those measurements cover a prior build and different scenarios. Current branch signed-device frame rate, CPU, energy, peak footprint and sustained memory drift are pending. [Historical performance audit](research/STRAP_UI_PERFORMANCE_AUDIT.md)

| Workload | Before vs. after procedure | Record |
| --- | --- | --- |
| Launch and tab navigation | Build base and candidate with identical Xcode and deployment settings. Use the same seeded app data. Measure cold/warm launch and switching through Home, Health, Humans and More. | Time to usable UI, p50/p95 interaction duration and slow frames |
| Sleep and trend charts | Load the same sparse and dense synthetic overnight/multi-month datasets. Scrub identical time ranges, change windows, and scroll, including periods with gaps. | p95 frame duration, main-thread time, allocations, peak memory and observed numeric samples |
| Synchronization with interaction | Replay the same input or sync the same equivalent queued range on hardware. Repeatedly navigate and scrub without a second data source or background job introducing drift. | Accepted records, throughput, transfer/save/analysis durations, dropped frames, live update cadence, errors and durable output |
| Sustained sync and idle tail | Continue for the comparable history duration. Measure idle before and after each run, and observe whether the process footprint returns toward baseline. | Peak and end footprint, footprint slope, CPU, background work and energy per time window |
| Connection and battery animations | Start from equal battery/connection preconditions, record scan and charge transitions with and without Reduce Motion. | Animation timing, UI hitches, energy and whether expected hardware callbacks remain responsive |

Report runner or device, OS/runtime, build settings, exact SHAs, seeded input ID, observation period and repeated-run statistics. For 60 FPS interaction, inspect the frame-time distribution around the 16.7 ms frame budget. Test the prior approximately 891 MB growth report under a comparable sustained sync and record the observed memory curve. [Native UI benchmark tests](../ios/StrapTests/UIPerformanceBenchmarkTests.swift) · [Historical commit profiler](../ios/Strap/Band/PerformanceProfiler.swift)

## Prioritized engineering backlog

| Priority | Remaining work | Evidence and completion gate |
| --- | --- | --- |
| P0 | Target iPhone and MG/5.0 validation of onboarding, readiness, reconnection, battery freshness, charging and sync durability | Complete applicable physical rows above. Analyze protocol issues separately with hardware evidence. |
| P0 | Native iOS and Watch validation and exact-head IPA artifact review | Collect current PR checks, logs, native test results and IPA identities; cross-check packaged metadata and UUID/entitlement expectations through the existing workflow. |
| P0 | Scope-approved screenshot baselines and same-input performance profiles | Capture deterministic native app images, review differences and record geometry, SSIM and ΔE2000 when reference terms and version allow. Record Instruments and device profiles for both revisions. |
| P1 | Complete smoke navigation across every nested sheet and preference, expand synthetic UI state fixtures | Cover empty, denied, stale, interrupted, unclassified, offline and large-history states across text sizes and safe areas. Keep hardware automation claims scoped to actual device evidence. |
| P1 | Reusable chart interaction and history rendering outside updated screens | Reuse gap- and extrema-preserving presentation across remaining health, activity and stress views with deterministic tests and performance baselines. |
| P1 | Better sleep disturbance and cycle insights | Establish validated events and separate them from movement bouts. Retain canonical classification and duration while adding any evidence-backed presentation. |
| P1 | Configurable weekly plan, richer local Journal insights, nested activity summaries and reminders | Add persistent local goals and evidence-backed insight detail. Confirm whether a current monthly feature exists before specifying it. |
| P1 | Strength Trainer activity workflow | Independently implement local exercise, sets and load tracking. Evaluate movement estimates as a separate project with real matched training evidence. |
| P2 | Healthspan contributor and Pace of Aging research, respiratory/optical and skin-temperature accuracy, VO₂ data provenance | Use independent validation and comparable inputs with algorithm guard review. Keep candidate uncertainty visible. |
| P2 | Opt-in cycle and pregnancy features, health record imports | Verify appropriate data scope and consent, and keep health data under local control. |
| P2 | ECG, Heart Screener and Blood Pressure Insights feasibility | Require signal quality, hardware and regulatory evidence appropriate to each feature before implementing clinical or eligibility claims. |
| P2 | Granular Watch Elite preferences and route validation | Verify supported trajectories, navigation prompts, delivery retry and SideStore installation on physical devices. |
| P2 | Community and feature variants needing external services or inaccessible references | Establish useful local functionality, consent model and availability evidence before scheduling. |

## Delivery gate

The source audit reviewed changed paths in open PRs #484 (Coach UI), #483 (respiratory/optical), #462 (Background Sync), #443 (BLE bridge research) and #438 (optical decoder). The candidate edit set preserves those paths. Recheck this comparison and `main` before accepting the consolidated PR. [Open pull requests](https://github.com/ribhupanwar/whoop-mg-client/pulls)

| Required evidence | Where it belongs |
| --- | --- |
| Non-draft, conflict-free PR and exact head SHA | GitHub PR head ref and commit. Recheck after each base update or push. |
| Six protocol checks | `tests` → `protocol-tests` for Ubuntu, Windows and macOS × Python 3.11 and 3.13. Local Linux testing supports one environment. |
| Algorithm guard | `algorithm-freeze` check for the evaluated head. |
| iOS test and IPA validation | `ios` → `build-test-ipa`. Confirm build metadata, native tests and downloaded IPA archives. |
| watchOS build and tests | `ios` → `build-test-watch`, plus archive structure checks for iPhone-only and Watch companion packages. |
| Visual test evidence | Current-head native UI run and per-fixture review. Keep approved screenshots with their manifest and actual comparison reports when available. |
| Required delivery artifacts | Exact-head job artifacts `STRAP-iPhone-Only-ipa`, `STRAP-Elite-Watch-ipa`, relevant entitlement plists and test results. Verify binary metadata and file hashes before reporting them as available. |

The merge gate requires every applicable item above to pass. Native simulator success and real device acceptance are independent results. [Protocol workflow](../.github/workflows/tests.yml) · [Algorithm workflow](../.github/workflows/algorithm-freeze.yml) · [iOS and Watch workflow](../.github/workflows/ios.yml)

## 2026-12-04 follow-up evidence

See [version-matched resource inventory](STRAP_UI_REFERENCE_INVENTORY.md), [exact-head CI and visual evidence](STRAP_VISUAL_PARITY_REPORT.md), [physical validation checklist](STRAP_HARDWARE_VALIDATION_CHECKLIST.md), and [implementation progress](STRAP_UI_IMPLEMENTATION_PROGRESS.md). No individual visual or physical status is upgraded without measurement. The existing source-level matrix remains authoritative for the prior audit.
