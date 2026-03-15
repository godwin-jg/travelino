-- Create stop_visits table for tracking visited stops in drive mode
CREATE TABLE IF NOT EXISTS public.stop_visits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  stop_id UUID NOT NULL REFERENCES public.stops(id) ON DELETE CASCADE,
  user_id UUID NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id) ON DELETE CASCADE,
  visited_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (stop_id, user_id)
);

ALTER TABLE public.stop_visits ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view their own stop visits"
  ON public.stop_visits FOR SELECT
  USING (user_id = auth.uid());

CREATE POLICY "Users can insert their own stop visits"
  ON public.stop_visits FOR INSERT
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "Users can update their own stop visits"
  ON public.stop_visits FOR UPDATE
  USING (user_id = auth.uid());

CREATE POLICY "Users can delete their own stop visits"
  ON public.stop_visits FOR DELETE
  USING (user_id = auth.uid());

CREATE INDEX idx_stop_visits_stop_id ON public.stop_visits(stop_id);
CREATE INDEX idx_stop_visits_user_id ON public.stop_visits(user_id);

-- Add DELETE policy for journal_entries
CREATE POLICY "Users can delete own journal entries"
  ON public.journal_entries FOR DELETE
  USING (user_id = auth.uid());
