-- Add is_favorite column to stops table
ALTER TABLE public.stops ADD COLUMN IF NOT EXISTS is_favorite BOOLEAN DEFAULT false;

-- Add duration_days column to trips table
ALTER TABLE public.trips ADD COLUMN IF NOT EXISTS duration_days INTEGER;

-- Update the trips check constraint to allow new categories
-- (categories are free-text on stops, no constraint needed)
