# Food Diary — independent local intake logging
The Food Diary is a separate, opt-in feature on Health. It does not participate in
Sleep, Recovery, Strain, band calorie expenditure, stress, BLE, historical sync
or Apple Health. No account, subscription, API key, hosted model or AI Coach
provider is needed.

## Evidence and limits
* Camera and photo import run Apple Vision text recognition and barcode detection
  on the device. Recognition of narrow/low-quality nutrition labels is not
  assured. Only an unambiguous printed basis with unit-bearing single-column
  values can populate a draft. Multi-column labels, repeated or conflicting
  serving/pack headers, prepared/as-sold ambiguity, inequalities, unknown units
  and missing observations are not guessed. Explicitly identified %RDA
  headings/percentages do not become nutrient amounts. OCR
  is not authoritative: every draft value and edible portion is editable.
  More than 120 recognized text observations or a line longer than 300
  characters permits a bounded review preview only, not an automatic nutrition
  draft; clipped text can conceal a competing nutrition basis.
* General Vision classification is only a possible image-name suggestion,
  not identification of every dish, ingredients, weight, portion or calories.
  Select a matching reference or manually enter the actual label/recipe. There is
  no numerical estimate automatically generated from an unlabelled photograph.
  Mixed recipes need separate ingredient entries; regional cooking methods,
  oil, sauces, and changes in water content matter. Missing information remains
  missing. A positive numerical value that underflows to zero is rejected. Daily totals use the current local calendar and label partial totals.
* Open Food Facts: explicit barcode-only opt-in per lookup. HTTPS read requests
  to the fixed OFF host, no redirects, cookies, persistent network cache,
  accounts, images, meal histories, or band/device identifiers. Network IP and
  app User-Agent are inherent. No writes or photo uploads. Pinned current v3.6
  nutrition input-set adapter: public OFF staging example returned HTTP 200.
  Its aggregated set contained estimated zero macros, while its packaging
  inputs did not; we intentionally exclude aggregate, estimate, prepared,
  inequality, computed-only and unsupported unit values. No search-as-you-type
  or auto-retry. One concurrent request, at least 5 seconds between calls,
  bounded response/timeout. Product identity and check digits are verified.
  Separate printed per100g/per100mL/serving sets must each be confirmed against
  the actual label; we never mix nutrients across these sets. A serving input
  must carry exact positive quantity and supported g/kg/mL/L unit within that
  input set; a global serving_size cannot stand in for it. Missing/offline product falls back
  to local manual label entry. Data is community-contributed and can be stale.
* USDA FoodData Central SR Legacy April 2018 (CC0), official CSV ZIP
  https://fdc.nal.usda.gov/fdc-datasets/FoodData_Central_sr_legacy_food_csv_2018-04.zip
  SHA-256 b80817294b8850530aaedf2e515c02593b1824f763a0ff356e5c2081643e6fd0.
  The bundled catalog selects 20 exact FDC food IDs and uses food.csv plus
  food_nutrient.csv nutrient IDs 1008 energy kcal, 1003 protein g, 1005
  carbohydrate g, 1004 fat g, 1079 fiber g, 2000 sugars g, 1093 sodium mg. Each
  record is per 100g edible food as published. The catalog keeps official food
  descriptions and local displayed aliases; no invented recipe or missing
  values. The USDA total carbohydrate convention is not identical to all
  international net-carbohydrate labels; no silent conversion is performed.
  139 published values, one missing sugar value. Commercial roti/naan and
  other equivalents are named as generic references, not Indian home recipes.
* No NIN IFCT 2017 redistribution: its copyright page requires prior written
  permission for electronic product use. Nutritionix has discontinued its public
  free-access tier. No proprietary food recognition weights are included.

## Privacy, persistence, and provenance
Separate app-private `StrapNutrition/diary-v1.json` in Application Support,
serialized by an actor. Atomic updates, complete file protection on iOS,
bounded 4 MiB/10,000 entries; malformed existing file fails closed. No images,
raw OCR text or private diary values are sent anywhere. No diary in sensor
backups or diagnostic ZIPs, and the directory is excluded from automatic OS
backup: use the clearly labeled private JSON export/import to preserve it across
reinstall. Export contains names, dates, sources and nutrients: chosen
destination only, not encrypted by STRAP. Restore merges identical entry IDs,
rejects conflicting duplicates and unsupported versions without overwrite.
Corrections and deletion verify the prior exact entry. Amounts, exact serving
or pack context where identified, and source reference IDs are retained. Changing
an already selected nutrition basis clears old nutrient values, portion and
source context instead of reinterpreting them. No missing nutrient defaults to
zero. Data
sources are shown on records, and OFF-derived product facts retain attribution.
No public mixed nutrition database or OFF product images are distributed;
any future public catalog distribution must separately satisfy licensing.

## Primary references
* Apple Vision local OCR:
  https://developer.apple.com/documentation/vision/recognizing-text-in-images
* Apple Vision barcodes:
  https://developer.apple.com/documentation/vision/vndetectbarcodesrequest
* Apple general image classification:
  https://developer.apple.com/documentation/vision/vnclassifyimagerequest
* Official OFF API and rate limits:
  https://openfoodfacts.github.io/openfoodfacts-server/api/
* OFF product lookup and barcode handling:
  https://openfoodfacts.github.io/documentation/docs/Product-Opener/v3/products/get-api-v3-product-code/
  https://openfoodfacts.github.io/openfoodfacts-server/api/tutorials/scanning-barcodes/
* OFF database ODbL, individual contents DBCL, images CC BY-SA:
  https://openfoodfacts.github.io/openfoodfacts-server/api/tutorials/license-be-on-the-legal-side/
* USDA download and public-domain licensing:
  https://fdc.nal.usda.gov/download-datasets/
  https://fdc.nal.usda.gov/
* ICMR-NIN IFCT copyright and raw-food limitations:
  https://nin.res.in/ebooks/IFCT2017_16122024.pdf
* Nutritionix access policy: https://developer.nutritionix.com/
* Food-photo challenge (multi-view depth and measured ingredient amounts;
  trained cafeterias are not representative validation for Indian home meals):
  https://github.com/google-research-datasets/Nutrition5k

## Validation gate
Synthetic/portable Foundation tests for parsing, units, portion conversion,
missing values, identity, bounded official-API fixtures, catalog exactness,
corruption, concurrent ingestion, atomic restore, edit/delete conflicts.
Native Apple build, camera/Photos permission, real label review and visual
tests still required before release. No accuracy or clinical claim.
