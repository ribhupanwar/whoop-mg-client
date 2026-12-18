# Android 5.483.0 native JNI census and general sport producer boundary

2026-12-15. New read-only analysis after the earlier Android DEX interpreter and general WAD producer reports. Actual mounted APKM re-read: 101,826,972 bytes; SHA256 7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0. Python ZIP and DEX class-data/ULEB128 parsing, GNU readelf --dyn-syms --wide and -d --wide on temporary copies of packaged ELF files. No execution of vendor code, protected bundle decryption, service calls, band operations or private sensor data.

## Native surface census

All four APK members checked for .so entries. Only the two architecture splits contain native libraries: 18 per ABI, 36 occurrences total, 81,276,416 uncompressed bytes.

| ABI | ELF files | bytes | named defined dynamic symbol rows | named undefined rows | Java_ exports |
| --- | ---: | ---: | ---: | ---: | ---: |
| arm64-v8a | 18 | 49772464 | 10263 | 2478 | 742 |
| armeabi-v7a | 18 | 31503952 | 10270 | 2490 | 742 |

Counts are symbol rows, not unique functions or a complete static function census. Selected case-insensitive defined dynamic-symbol regex (whoop, sport.?id, workout.?detect, activity.?classif, exercise.?classif, motion.?classif) returned zero matches across both ABIs. Export names are not proof of absent behavior.

Independent DEX class-data scan of all 12 DEX files found 521,441 code entries and 1,638 ACC_NATIVE declarations across 303 declaring classes. Native declaration counts by DEX: classes 904, classes3 35, classes4 31, classes10 93, classes11 575, others zero. Zero declarations in com/whoop namespace. Owners partition into Mapbox (876), WebRTC (403), github/Crow-Misia YUV (208), TensorFlow Lite (53), Google (31, of which 30 LiteRT and one other Google declaration), Amplitude (28), Sentry (17), SEON (8), AndroidX graphics (8), AndroidX DataStore (4), RootBeer (2). All are recognizable library namespace declarations; this does not prove their callers are unrelated to WHOOP activity logic.

## Concrete JNI ownership

ARM64 name matching of Java_ exports against DEX native declarations (JNI-escaped class+method short name or long-name prefix, not exact overloaded-signature resolution) yields 741 declarations with one library candidate, 897 unmatched.

| library | candidate matched declarations | actual Java_ exports |
| --- | ---: | ---: |
| libLiteRt.so | 53 | 53 |
| liblitert_jni.so | 30 | 30 |
| libjingle_peerconnection_so.so | 206 | 206 |
| libhmsjingle_peerconnection_so.so | 189 | 189 |
| libyuv_android.so | 208 | 208 |
| libquickjs-android-wrapper.so | 27 | 28 |
| libsentry-android.so | 17 | 17 |
| libdatastore_shared_counter.so | 4 | 4 |
| libseon2.so | 3 | 3 |
| libtoolChecker.so | 2 | 2 |
| libnatdet.so | 1 | 1 |
| libpgs.so | 1 | 1 |

libnatdet.so actual exported JNI owner is io.seon.androidsdk.service.NativeDetector, not a WHOOP general activity classifier. libpgs.so owner PageSizeUtil in the same SDK. libLiteRt.so exports org.tensorflow.lite JNI; liblitert_jni.so exports com.google.ai.edge.litert CompiledModel/Environment/TensorBuffer. This identifies runtime libraries, not additional deployed models. Existing exact direct DEX inference trace identifies exercise and repetition paths; neither proven a general sport producer.

Unmatched declarations by namespace group: Mapbox 876, WebRTC 8, AndroidX graphics 8, SEON 3, Amplitude 1, Google 1. Both ABIs expose JNI_OnLoad in libandroidx.graphics.path.so, libhmsjingle_peerconnection_so.so, libjingle_peerconnection_so.so, libmapbox-common.so, libmapbox-maps.so, libseon.so, libyuv_android.so. Dynamic registration is a remaining coverage limitation; no exhaustive RegisterNatives analysis, native control-flow proof, or dynamic code/resource loading analysis. Other exports/dependencies do not provide an identified WHOOP-specific native general classifier entry in this census.

## Disposition

No verified additional general sport inference entry from the packaged native JNI surface. This narrows the separate native-classifier hypothesis, but does not exclude obfuscated or dynamically loaded code, general ML runtime execution with different inputs, server computation or dynamically obtained models. Do not repeat identical filename and exported-symbol scans absent a new lead. Prior evidence for local strength rep/exercise inference and auto WAD placeholder/interval upload remains intact. Strong backend hypothesis is not exclusive-location proof. A distinct next lead is general predicted-activity response mapping and any shipped offline feature or model loader not covered by existing inference traces; paired automatically labelled real workouts are still needed.

Only this research report added. No production code, band settings, algorithms, native CI or protected assets changed.
