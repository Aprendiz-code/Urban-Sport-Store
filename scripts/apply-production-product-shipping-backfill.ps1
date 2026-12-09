$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$expectedHeaders = @(
  'id', 'sku', 'name',
  'shipping_weight_grams', 'shipping_length_cm', 'shipping_width_cm',
  'shipping_height_cm', 'shipping_declared_value_cop', 'shipping_units_per_guide'
)
$repoRoot = Split-Path -Parent $PSScriptRoot
$csvPath = Join-Path $repoRoot 'output/products_shipping_backfill_template.csv'
$records = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)

if ($records.Count -ne 135) {
  throw "Expected 135 CSV rows; found $($records.Count). No database connection was opened."
}

$actualHeaders = @($records[0].PSObject.Properties.Name)
if (($actualHeaders -join '|') -cne ($expectedHeaders -join '|')) {
  throw 'CSV headers or order do not match the expected template. No database connection was opened.'
}

$culture = [System.Globalization.CultureInfo]::InvariantCulture
$integerStyle = [System.Globalization.NumberStyles]::Integer
$decimalStyle = [System.Globalization.NumberStyles]::AllowLeadingSign -bor
  [System.Globalization.NumberStyles]::AllowDecimalPoint
$seenIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$values = [System.Collections.Generic.List[string]]::new()

function ConvertTo-SqlTextLiteral([string]$value) {
  return "'$(($value).Replace("'", "''"))'"
}

foreach ($record in $records) {
  $productId = [guid]::Empty
  if (-not [guid]::TryParse($record.id, [ref]$productId)) {
    throw "Invalid product UUID in CSV row for SKU '$($record.sku)'. No database connection was opened."
  }
  if (-not $seenIds.Add($productId.ToString('D'))) {
    throw "Duplicate product UUID in CSV: $productId. No database connection was opened."
  }
  if ([string]::IsNullOrWhiteSpace($record.sku) -or [string]::IsNullOrWhiteSpace($record.name)) {
    throw "SKU and name are required for product $productId. No database connection was opened."
  }

  $weight = 0
  $length = [decimal]0
  $width = [decimal]0
  $height = [decimal]0
  $declaredValue = [decimal]0
  $unitsPerGuide = 0

  if (-not [int]::TryParse($record.shipping_weight_grams, $integerStyle, $culture, [ref]$weight) -or $weight -le 0) {
    throw "shipping_weight_grams must be a positive integer for product $productId. No database connection was opened."
  }
  if (-not [decimal]::TryParse($record.shipping_length_cm, $decimalStyle, $culture, [ref]$length) -or $length -le 0) {
    throw "shipping_length_cm must be positive for product $productId. No database connection was opened."
  }
  if (-not [decimal]::TryParse($record.shipping_width_cm, $decimalStyle, $culture, [ref]$width) -or $width -le 0) {
    throw "shipping_width_cm must be positive for product $productId. No database connection was opened."
  }
  if (-not [decimal]::TryParse($record.shipping_height_cm, $decimalStyle, $culture, [ref]$height) -or $height -le 0) {
    throw "shipping_height_cm must be positive for product $productId. No database connection was opened."
  }
  if (-not [decimal]::TryParse($record.shipping_declared_value_cop, $decimalStyle, $culture, [ref]$declaredValue) -or $declaredValue -le 0) {
    throw "shipping_declared_value_cop must be positive for product $productId. No database connection was opened."
  }
  if ([decimal]::Round($length, 2) -ne $length -or
      [decimal]::Round($width, 2) -ne $width -or
      [decimal]::Round($height, 2) -ne $height -or
      [decimal]::Round($declaredValue, 2) -ne $declaredValue) {
    throw "Shipping dimensions and declared value may have at most two decimal places for product $productId. No database connection was opened."
  }
  if (-not [int]::TryParse($record.shipping_units_per_guide, $integerStyle, $culture, [ref]$unitsPerGuide) -or $unitsPerGuide -ne 1) {
    throw "shipping_units_per_guide must be 1 for product $productId. No database connection was opened."
  }

  $skuLiteral = ConvertTo-SqlTextLiteral $record.sku
  $nameLiteral = ConvertTo-SqlTextLiteral $record.name
  $values.Add((
    "('$($productId.ToString('D'))'::uuid, $skuLiteral, $nameLiteral, $weight, " +
    "$($length.ToString($culture)), $($width.ToString($culture)), " +
    "$($height.ToString($culture)), $($declaredValue.ToString($culture)), $unitsPerGuide)"
  ))
}

$productionUrl = $env:PRODUCTION_DB_URL
if ([string]::IsNullOrWhiteSpace($productionUrl) -or
    $productionUrl.IndexOf('geapxdyyfmygqrqfnier', [System.StringComparison]::OrdinalIgnoreCase) -lt 0 -or
    $productionUrl.IndexOf('koeswielhuknungxmrht', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
  throw 'Production destination validation failed. No database connection was opened.'
}

$sql = @"
BEGIN;

CREATE TEMP TABLE _a3_shipping_backfill_input (
  id uuid PRIMARY KEY,
  sku text NOT NULL,
  name text NOT NULL,
  shipping_weight_grams integer NOT NULL,
  shipping_length_cm numeric(8, 2) NOT NULL,
  shipping_width_cm numeric(8, 2) NOT NULL,
  shipping_height_cm numeric(8, 2) NOT NULL,
  shipping_declared_value_cop numeric(12, 2) NOT NULL,
  shipping_units_per_guide integer NOT NULL
) ON COMMIT DROP;

INSERT INTO pg_temp._a3_shipping_backfill_input (
  id, sku, name, shipping_weight_grams, shipping_length_cm, shipping_width_cm,
  shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
) VALUES
$($values -join ",`n");

DO `$backfill`$
DECLARE
  v_expected integer := $($records.Count);
  v_updated integer;
BEGIN
  IF (SELECT count(*) FROM public.products WHERE is_active IS TRUE) <> v_expected
    OR EXISTS (
      SELECT 1 FROM public.products AS product
      WHERE product.is_active IS TRUE
        AND NOT EXISTS (
          SELECT 1 FROM pg_temp._a3_shipping_backfill_input AS input
          WHERE input.id = product.id
        )
    )
    OR EXISTS (
      SELECT 1 FROM pg_temp._a3_shipping_backfill_input AS input
      LEFT JOIN public.products AS product ON product.id = input.id
      WHERE product.id IS NULL OR product.is_active IS NOT TRUE
    )
    OR EXISTS (
      SELECT 1
      FROM pg_temp._a3_shipping_backfill_input AS input
      JOIN public.products AS product ON product.id = input.id
      WHERE product.sku IS DISTINCT FROM input.sku
         OR product.name IS DISTINCT FROM input.name
    ) THEN
    RAISE EXCEPTION 'CSV product IDs do not exactly match the current active product set';
  END IF;

  UPDATE public.products AS product
  SET shipping_weight_grams = input.shipping_weight_grams,
      shipping_length_cm = input.shipping_length_cm,
      shipping_width_cm = input.shipping_width_cm,
      shipping_height_cm = input.shipping_height_cm,
      shipping_declared_value_cop = input.shipping_declared_value_cop,
      shipping_units_per_guide = input.shipping_units_per_guide
  FROM pg_temp._a3_shipping_backfill_input AS input
  WHERE product.id = input.id;
  GET DIAGNOSTICS v_updated = ROW_COUNT;

  IF v_updated <> v_expected THEN
    RAISE EXCEPTION 'Expected to update % products; updated %', v_expected, v_updated;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.products
    WHERE shipping_weight_grams IS NULL
       OR shipping_length_cm IS NULL
       OR shipping_width_cm IS NULL
       OR shipping_height_cm IS NULL
       OR shipping_declared_value_cop IS NULL
       OR shipping_units_per_guide IS NULL
  ) THEN
    RAISE EXCEPTION 'Post-backfill validation failed: at least one product has NULL shipping metadata';
  END IF;

  RAISE NOTICE 'BACKFILL_ROWS_UPDATED=%', v_updated;
END;
`$backfill`$;

COMMIT;
"@

$sql | docker run --rm -i postgres:16 psql $productionUrl -X -v ON_ERROR_STOP=1 -f -
if ($LASTEXITCODE -ne 0) {
  throw "Docker/psql failed with exit code $LASTEXITCODE. Check psql output; the transaction was not committed."
}