-- ==========================================
-- USER FEEDBACK TABLE (run in Supabase SQL Editor)
-- Fixes "Failed to submit feedback" when table/policies are missing
-- ==========================================

CREATE TABLE IF NOT EXISTS public.user_feedback (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    rating INTEGER NOT NULL CHECK (rating >= 1 AND rating <= 5),
    comments TEXT,
    category TEXT NOT NULL DEFAULT 'general', -- 'bug', 'suggestion', 'general'
    created_at TIMESTAMPTZ DEFAULT now()
);

-- Optional: index for admin dashboards / sorting by date
CREATE INDEX IF NOT EXISTS idx_user_feedback_created_at
    ON public.user_feedback (created_at DESC);

ALTER TABLE public.user_feedback ENABLE ROW LEVEL SECURITY;

-- Drop old policies if re-running this script
DROP POLICY IF EXISTS "Users can insert own feedback" ON public.user_feedback;
DROP POLICY IF EXISTS "Everyone can read feedback" ON public.user_feedback;
DROP POLICY IF EXISTS "Users can read own feedback" ON public.user_feedback;

CREATE POLICY "Users can insert own feedback"
    ON public.user_feedback FOR INSERT
    WITH CHECK (auth.uid() = user_id OR user_id IS NULL);

CREATE POLICY "Users can read own feedback"
    ON public.user_feedback FOR SELECT
    USING (auth.uid() = user_id OR user_id IS NULL);

-- Optional: allow authenticated users to read aggregate feedback (app shows thank-you only)
-- Uncomment if you build an admin feedback dashboard:
-- CREATE POLICY "Everyone can read feedback"
--     ON public.user_feedback FOR SELECT
--     USING (true);
