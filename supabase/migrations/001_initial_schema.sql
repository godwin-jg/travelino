-- ============================================================
-- Travelino — Initial Schema Migration
-- ============================================================

-- ────────────────────────────────────────────────────────────
-- 0. Extensions
-- ────────────────────────────────────────────────────────────
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ────────────────────────────────────────────────────────────
-- 1. Shared trigger function: auto-update updated_at
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.update_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ────────────────────────────────────────────────────────────
-- 2. profiles
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.profiles (
  id              UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name    TEXT,
  avatar_url      TEXT,
  preferred_vehicle_id UUID,  -- FK added after vehicles table exists
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_profiles_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

-- ────────────────────────────────────────────────────────────
-- 3. vehicles
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.vehicles (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id                   UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  name                      TEXT NOT NULL,
  type                      TEXT NOT NULL CHECK (type IN ('car', 'bike', 'suv', 'van', 'bus')),
  mileage_km_per_liter      DOUBLE PRECISION NOT NULL,
  fuel_tank_capacity_liters DOUBLE PRECISION,
  created_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_vehicles_updated_at
  BEFORE UPDATE ON public.vehicles
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

-- Now add the deferred FK from profiles → vehicles
ALTER TABLE public.profiles
  ADD CONSTRAINT fk_profiles_preferred_vehicle
  FOREIGN KEY (preferred_vehicle_id) REFERENCES public.vehicles(id) ON DELETE SET NULL;

-- ────────────────────────────────────────────────────────────
-- 4. trips
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.trips (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id             UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title               TEXT,
  start_location_name TEXT NOT NULL,
  start_lat           DOUBLE PRECISION NOT NULL,
  start_lng           DOUBLE PRECISION NOT NULL,
  end_location_name   TEXT NOT NULL,
  end_lat             DOUBLE PRECISION NOT NULL,
  end_lng             DOUBLE PRECISION NOT NULL,
  budget              DOUBLE PRECISION,
  budget_spent        DOUBLE PRECISION DEFAULT 0,
  vehicle_id          UUID REFERENCES public.vehicles(id) ON DELETE SET NULL,
  status              TEXT NOT NULL DEFAULT 'draft'
                        CHECK (status IN ('draft', 'planned', 'active', 'completed')),
  ai_itinerary        JSONB,
  share_code          TEXT UNIQUE,
  vibe_tags           TEXT[] DEFAULT '{}',
  stay_preference     TEXT DEFAULT 'without'
                        CHECK (stay_preference IN ('with', 'without')),
  started_at          TIMESTAMPTZ,
  completed_at        TIMESTAMPTZ,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_trips_updated_at
  BEFORE UPDATE ON public.trips
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

-- ────────────────────────────────────────────────────────────
-- 5. stops
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.stops (
  id                          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_id                     UUID NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  place_id                    TEXT,
  name                        TEXT NOT NULL,
  lat                         DOUBLE PRECISION NOT NULL,
  lng                         DOUBLE PRECISION NOT NULL,
  category                    TEXT CHECK (category IN (
                                'temple', 'mountain', 'beach', 'waterfall', 'museum',
                                'restaurant', 'hotel', 'petrol_station', 'viewpoint',
                                'park', 'market', 'other'
                              )),
  entry_fee                   DOUBLE PRECISION DEFAULT 0,
  estimated_duration_minutes  INT,
  vibe_tags                   TEXT[] DEFAULT '{}',
  is_hidden_gem               BOOLEAN DEFAULT false,
  is_selected                 BOOLEAN DEFAULT true,
  order_index                 INT NOT NULL DEFAULT 0,
  review_count                INT,
  average_rating              DOUBLE PRECISION,
  opening_hours               JSONB,
  photo_urls                  TEXT[] DEFAULT '{}',
  estimated_arrival           TIMESTAMPTZ,
  created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_stops_updated_at
  BEFORE UPDATE ON public.stops
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

-- ────────────────────────────────────────────────────────────
-- 6. trip_collaborators
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.trip_collaborators (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_id    UUID NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  user_id    UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  role       TEXT NOT NULL DEFAULT 'viewer' CHECK (role IN ('editor', 'viewer')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (trip_id, user_id)
);

-- ────────────────────────────────────────────────────────────
-- 7. journal_entries
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.journal_entries (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_id     UUID NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  stop_id     UUID REFERENCES public.stops(id) ON DELETE SET NULL,
  user_id     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  entry_type  TEXT NOT NULL CHECK (entry_type IN ('visit', 'photo', 'note', 'milestone')),
  content     TEXT,
  photo_url   TEXT,
  ai_summary  TEXT,
  recorded_at TIMESTAMPTZ DEFAULT now(),
  lat         DOUBLE PRECISION,
  lng         DOUBLE PRECISION,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ────────────────────────────────────────────────────────────
-- 8. Indexes
-- ────────────────────────────────────────────────────────────
CREATE INDEX idx_trips_user_id              ON public.trips(user_id);
CREATE INDEX idx_trips_share_code           ON public.trips(share_code);
CREATE INDEX idx_stops_trip_id              ON public.stops(trip_id);
CREATE INDEX idx_trip_collaborators_trip_id ON public.trip_collaborators(trip_id);
CREATE INDEX idx_trip_collaborators_user_id ON public.trip_collaborators(user_id);
CREATE INDEX idx_journal_entries_trip_id    ON public.journal_entries(trip_id);

-- ────────────────────────────────────────────────────────────
-- 9. Auto-create profile on auth.users insert
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.profiles (id, display_name, avatar_url)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data ->> 'display_name', NEW.raw_user_meta_data ->> 'full_name', NEW.raw_user_meta_data ->> 'name'),
    NEW.raw_user_meta_data ->> 'avatar_url'
  );
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- ============================================================
-- 10. Row-Level Security
-- ============================================================

-- ── Helper: check if caller is a collaborator on a trip ─────
CREATE OR REPLACE FUNCTION public.is_trip_collaborator(p_trip_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.trip_collaborators
    WHERE trip_id = p_trip_id AND user_id = auth.uid()
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.is_trip_editor(p_trip_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.trip_collaborators
    WHERE trip_id = p_trip_id AND user_id = auth.uid() AND role = 'editor'
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.is_trip_owner(p_trip_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.trips
    WHERE id = p_trip_id AND user_id = auth.uid()
  );
$$ LANGUAGE sql STABLE SECURITY DEFINER;

-- ── profiles ────────────────────────────────────────────────
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY profiles_select ON public.profiles
  FOR SELECT USING (id = auth.uid());

CREATE POLICY profiles_update ON public.profiles
  FOR UPDATE USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- ── vehicles ────────────────────────────────────────────────
ALTER TABLE public.vehicles ENABLE ROW LEVEL SECURITY;

CREATE POLICY vehicles_select ON public.vehicles
  FOR SELECT USING (user_id = auth.uid());

CREATE POLICY vehicles_insert ON public.vehicles
  FOR INSERT WITH CHECK (user_id = auth.uid());

CREATE POLICY vehicles_update ON public.vehicles
  FOR UPDATE USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

CREATE POLICY vehicles_delete ON public.vehicles
  FOR DELETE USING (user_id = auth.uid());

-- ── trips ───────────────────────────────────────────────────
ALTER TABLE public.trips ENABLE ROW LEVEL SECURITY;

-- Owner: full CRUD
CREATE POLICY trips_owner_select ON public.trips
  FOR SELECT USING (user_id = auth.uid());

CREATE POLICY trips_owner_insert ON public.trips
  FOR INSERT WITH CHECK (user_id = auth.uid());

CREATE POLICY trips_owner_update ON public.trips
  FOR UPDATE USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

CREATE POLICY trips_owner_delete ON public.trips
  FOR DELETE USING (user_id = auth.uid());

-- Collaborators: can view
CREATE POLICY trips_collaborator_select ON public.trips
  FOR SELECT USING (public.is_trip_collaborator(id));

-- Collaborators with editor role: can update
CREATE POLICY trips_collaborator_update ON public.trips
  FOR UPDATE USING (public.is_trip_editor(id))
  WITH CHECK (public.is_trip_editor(id));

-- ── stops ───────────────────────────────────────────────────
ALTER TABLE public.stops ENABLE ROW LEVEL SECURITY;

-- Owner of the parent trip: full CRUD
CREATE POLICY stops_owner_select ON public.stops
  FOR SELECT USING (public.is_trip_owner(trip_id));

CREATE POLICY stops_owner_insert ON public.stops
  FOR INSERT WITH CHECK (public.is_trip_owner(trip_id));

CREATE POLICY stops_owner_update ON public.stops
  FOR UPDATE USING (public.is_trip_owner(trip_id))
  WITH CHECK (public.is_trip_owner(trip_id));

CREATE POLICY stops_owner_delete ON public.stops
  FOR DELETE USING (public.is_trip_owner(trip_id));

-- Collaborators: can view
CREATE POLICY stops_collaborator_select ON public.stops
  FOR SELECT USING (public.is_trip_collaborator(trip_id));

-- Editors: can update
CREATE POLICY stops_collaborator_update ON public.stops
  FOR UPDATE USING (public.is_trip_editor(trip_id))
  WITH CHECK (public.is_trip_editor(trip_id));

-- ── trip_collaborators ──────────────────────────────────────
ALTER TABLE public.trip_collaborators ENABLE ROW LEVEL SECURITY;

-- Trip owner: full CRUD on collaborator rows
CREATE POLICY collab_owner_select ON public.trip_collaborators
  FOR SELECT USING (public.is_trip_owner(trip_id));

CREATE POLICY collab_owner_insert ON public.trip_collaborators
  FOR INSERT WITH CHECK (public.is_trip_owner(trip_id));

CREATE POLICY collab_owner_update ON public.trip_collaborators
  FOR UPDATE USING (public.is_trip_owner(trip_id))
  WITH CHECK (public.is_trip_owner(trip_id));

CREATE POLICY collab_owner_delete ON public.trip_collaborators
  FOR DELETE USING (public.is_trip_owner(trip_id));

-- Collaborators: can see their own membership
CREATE POLICY collab_self_select ON public.trip_collaborators
  FOR SELECT USING (user_id = auth.uid());

-- ── journal_entries ─────────────────────────────────────────
ALTER TABLE public.journal_entries ENABLE ROW LEVEL SECURITY;

-- Trip owner and collaborators: can view
CREATE POLICY journal_owner_select ON public.journal_entries
  FOR SELECT USING (public.is_trip_owner(trip_id));

CREATE POLICY journal_collaborator_select ON public.journal_entries
  FOR SELECT USING (public.is_trip_collaborator(trip_id));

-- Trip owner: can insert and update
CREATE POLICY journal_owner_insert ON public.journal_entries
  FOR INSERT WITH CHECK (public.is_trip_owner(trip_id));

CREATE POLICY journal_owner_update ON public.journal_entries
  FOR UPDATE USING (public.is_trip_owner(trip_id))
  WITH CHECK (public.is_trip_owner(trip_id));

-- Editors: can insert and update
CREATE POLICY journal_editor_insert ON public.journal_entries
  FOR INSERT WITH CHECK (public.is_trip_editor(trip_id));

CREATE POLICY journal_editor_update ON public.journal_entries
  FOR UPDATE USING (public.is_trip_editor(trip_id))
  WITH CHECK (public.is_trip_editor(trip_id));
