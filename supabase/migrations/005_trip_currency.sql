-- Adds a currency column to trips so each trip can display prices in its
-- local currency. Nullable: older rows backfill on first open via reverse
-- geocoding of the start location.
ALTER TABLE trips
  ADD COLUMN IF NOT EXISTS currency TEXT;

COMMENT ON COLUMN trips.currency IS
  'ISO 4217 currency code (e.g. INR, USD) inferred from the trip''s start location at creation. Used to format prices throughout the app.';
