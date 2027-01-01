# Engineering handoff: native validation

The repository-level STRAP_MASTER_MEMORY.md records dated engineering handoffs, not proof of the currently installed IPA's behavior.

For a handoff involving the iOS application, verify the exact candidate revision against the six protocol jobs, algorithm regression guard, native iPhone tests, watchOS tests and both IPA artifacts. Keep real-device replay evidence distinct from simulator results and retain historical data and manual corrections. Record any missing checks before merging.

This documentation is outside XcodeGen target source directories. It changes no application behavior. It also requests native CI for the documentation-only PR through the existing `ios/**` path filter.
