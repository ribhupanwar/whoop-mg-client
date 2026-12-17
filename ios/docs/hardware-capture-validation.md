# Hardware capture evidence: native compatibility gate

The Python capture reader and Windows BLE research bridge are independent of the native iOS client. Before integrating changes to capture decoding or reassembly, run the existing protocol matrix, algorithm regression guard, iPhone native test/IPA job and watchOS build/test job. Check the exact candidate revision and both IPA artifacts.

Do not treat synthetic fixtures, protocol tests or simulator results as physical-device validation. Keep original captures private and preserve unsupported record payloads for later research.

This documentation is outside XcodeGen target source directories. It changes no application behavior and requests native CI through the existing `ios/**` path filter.
