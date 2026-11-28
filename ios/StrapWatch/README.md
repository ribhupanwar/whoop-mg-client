# STRAP on Apple Watch

Start Outdoor Run on the Watch. Swipe for heart rate, route and workout controls.
Finish and Save writes a local run and requests an Apple Health workout save.
The paired iPhone receives the run in GPS run history when WatchConnectivity
delivers it. The Watch can record without a phone nearby or an LTE connection.

Import a GPX track or route from **More → Apple Watch Routes** on iPhone.
Wait for it to appear in **Route Preview** before leaving your phone. The Watch
stores the route geometry and records breadcrumbs. Back to Start draws the
breadcrumbs in reverse. The route view uses stored geometry without basemap
tiles. GPX route points named “Turn left”, “Turn right” or “Continue straight”
can trigger turn prompts. Voice Coach supports kilometer splits, pace target
alerts, heart-rate zone changes and off-route announcements in English or
installed Hindi voices. Set your maximum heart rate to display zones. Pair
AirPods to the Watch before heading out.

Heart rate and active energy come from the Watch's HealthKit workout builder.
Distance and pace come from the Watch's location fixes. The Watch does not
connect to WHOOP over BLE. Cadence and strain are not calculated. STRAP does
not have its own authorized Strava OAuth integration. For a manual upload,
open **More → Health Integrations → Strava → Apple Watch Runs** on the iPhone.
Select the synced run, prepare its FIT file, save it to Files, then open
Strava’s uploader. Check Strava before uploading a run that Apple Health
may have already imported.

## Signing and installation

CI builds an ad-hoc signed candidate called `Strap-Watch-unsigned.ipa` and
preserves the existing iPhone-only `Strap-unsigned.ipa`. Ad-hoc signing is
for inspecting the package. It cannot install the Watch app.

For device testing, generate the Xcode project on a Mac with Xcode 26 and its
iOS and watchOS platforms installed. Use an Apple ID on a development team
with provisioning for HealthKit on the iPhone and Watch targets and the
existing iPhone/widget App Group. Choose the same team for all three targets,
enable signing locally, and use profiles and bundle identifiers authorized
by that team. If changing identifiers, update the Watch companion identifier
and the App Group consistently. Register the iPhone and paired Watch for
development and enable Developer Mode as required by Xcode. A free Personal
Team may lack the required capabilities. Deploy to the paired devices with
Xcode or use provisioning through Apple's distribution channels.

This build has no verified SideStore installation path for the embedded
Watch app. Installing or re-signing the iPhone IPA alone does not provision
the Watch. Verify deployment and HealthKit authorization on physical devices,
along with background GPS, audio routing, interruption recovery, and syncing
after a run with the iPhone out of range.
