# Remaining screen source review

This is a bounded read-only presentation pass alongside the V3 UI work. The base is `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`; other assigned owners are concurrently updating navigation, global components and Sleep. This report distinguishes actual source behavior from risks still needing native rendering. It is not an assertion that every reachable screen or Dynamic Type size has been rendered and approved.

## Concrete findings and disposition

| Screen / source location | Evidence | Disposition |
|---|---|---|
| `MetricHistoryView.body` header | A fixed 178-point block with two 44-point arrow frames and two 8-point gaps left 74 points for a complete date string. Long ranges were scaled and limited to one line. | Responsive header implemented in this lane. Dates, windows, averages, chart data and selection logic retained. New captures pending. |
| `MetricDetailView.dateControl` and principal toolbar | The original date-control view was defined but the principal title exposed previous/next date only through its context menu. | Root now makes the existing control visible. This lane did not edit that file or its day selection. |
| `ProfileEditor` / `ProfileAvatarView` | The menu changed `draftAvatar`, but artwork read saved `@AppStorage` values until Save. | Presentation-only draft overrides implemented after root authorization. Save and back behavior retained; native interaction check pending. |

## Reviewed routes and remaining checks

| Route / component read | Source-backed assessment | Appropriate remaining native check |
|---|---|---|
| Profile header, highlights, activity summary | Header/name and stat rows can grow vertically; there is no explicit one-line cap in the full Profile header. Stored-data summaries and scale math were not changed. | Long user name and long activity label; edit sheet with keyboard; draft-avatar tests above. |
| `MoreSettingsDetailRow` and More menu | Titles/subtitles wrap vertically; rows have minimum 44-point targets. Fixed-size action/status badges reserve their intrinsic width. Navigation routes remain connected in `MoreView`. | Small width and long permission/status text, scroll to lower menu entries, then navigate back. A lower row being offscreen is not itself clipping. |
| Health & Activity Settings | Main content uses the shared scrollable `Screen`; editable numbers have explicit input fields and profile confirmation controls. Date-of-birth and pairing use existing sheets. | Number-pad dismissal, profile confirmation buttons, birth-date sheet Done, and long import/permission messages. No persistence or permission behavior was changed here. |
| Hybrid Intelligence settings | Standard `Form` sections retain provider selection, key status and cancellation. Sending uses the existing separate confirmation dialog; leaving cancels the task. | Keyboard, long endpoint/model strings and long results. Do not send credentials or a health summary merely to obtain a screenshot. |
| Firmware Image Lab | Long image names/hashes wrap; text is selectable. Local image import and simulation remain separate from the explicitly disabled hardware installation row. | Long file name/hash and error wrapping in a local fixture. No firmware command is needed for visual validation. |
| Journal | Questions retain explicit unanswered/Yes/No choices; the notes editor has a 90-point scrollable editing region. Question rows pair flexible text with a picker capped at 165 points. | Long question and accessibility sizes, notes keyboard, Customize sheet, saved-state feedback. A fixed editing region is not evidence of lost notes. |
| Training Plan | Weekly rows are explicitly described as a plan skeleton. Last-night actual and configured need remain different fields, with missing actual shown as a dash. | Date/time and long activity labels at narrow widths. No generated training programme or new score is claimed. |
| `GPSRunView` active session | Existing strain/map pages retain a native paged view. Only the actual timer header overlays the map; swipe gestures are not covered by a full-page transparent overlay. Existing pause/resume, save and discard confirmations remain. | Page swipe, map gesture, elapsed value at large durations, pause/resume and dismissal in a test fixture. Do not start or discard the owner's real activity for a screenshot. |
| Guided Breathing | The existing circle animation respects Reduce Motion and stops on background/disappearance. It does not write a new stress score. | Start/stop, background return and Reduce Motion; inspect text at the fixed illustration size. |
| AI Coach transcript/composer | The transcript scrolls; composer accepts one to four lines, with keyboard dismissal around attachment actions. Separate settings and consent flows remain. | Long message/attachment title, keyboard, large text and empty state. No cloud request is required to inspect layout. |

## Boundaries

This pass does not report an additional confirmed clipping defect in the unrendered routes. Source flexibility is useful evidence but does not establish actual UIKit/SwiftUI layout or accessibility-query behavior. The route inventory is tracked separately in `SCREEN_INVENTORY_DRAFT.md`, and the native screenshot/test owner supplies runtime evidence.

The Home history selector intentionally changes the activity history while the score area remains labeled as latest; it is not reported here as an undisclosed wrong-night bug. START ACTIVITY reaches the live GPS session; manual ADD is a different flow. Production Watch entry is `StrapWatchApp`; the research `WatchRootView` is not substituted into the app inventory.

No calculations, missing-data qualification, imports, capture decoding, storage or remote-send behavior were changed by this read-only pass. The only additional edit authorized from it was the Profile draft-preview correction described above.
