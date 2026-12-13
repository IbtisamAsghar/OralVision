-- ==========================================
-- SQL MIGRATION FOR TELE-DENTISTRY, BILLING,
-- NOTIFICATIONS, AND USER FEEDBACK MODULES
-- ==========================================

-- 1. TELE-DENTISTRY CHAT MESSAGES TABLE
CREATE TABLE IF NOT EXISTS public.tele_chat_messages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    sender_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
    receiver_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
    message TEXT NOT NULL,
    report_type TEXT DEFAULT 'none', -- 'scan', 'symptom', or 'none'
    report_id UUID,                 -- References scan_history.id or symptom_history.id
    created_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.tele_chat_messages ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can insert own sent messages"
    ON public.tele_chat_messages FOR INSERT
    WITH CHECK (auth.uid() = sender_id);

CREATE POLICY "Users can read own messages (sent or received)"
    ON public.tele_chat_messages FOR SELECT
    USING (auth.uid() = sender_id OR auth.uid() = receiver_id);


-- 2. BILLING & PAYMENTS HISTORY TABLE
CREATE TABLE IF NOT EXISTS public.billing_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    patient_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
    appointment_id UUID REFERENCES public.appointments(id) ON DELETE CASCADE,
    amount NUMERIC(10, 2) NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending', -- 'pending', 'paid', 'refunded'
    payment_method TEXT NOT NULL DEFAULT 'Stripe', -- 'Stripe', 'PayPal', etc.
    transaction_id TEXT,
    created_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.billing_history ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Patients manage own bills"
    ON public.billing_history FOR ALL
    USING (auth.uid() = patient_id)
    WITH CHECK (auth.uid() = patient_id);

CREATE POLICY "Dentists can read bills for appointments they hold"
    ON public.billing_history FOR SELECT
    USING (EXISTS (
        SELECT 1 FROM public.appointments a 
        WHERE a.id = appointment_id AND a.dentist_id = auth.uid()
    ));


-- 3. NOTIFICATIONS TABLE (SYSTEM INBOX)
CREATE TABLE IF NOT EXISTS public.notifications (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    type TEXT NOT NULL, -- 'appointment', 'report', 'reminder', 'payment'
    is_read BOOLEAN DEFAULT false,
    created_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users manage own notifications"
    ON public.notifications FOR ALL
    USING (auth.uid() = user_id)
    WITH CHECK (auth.uid() = user_id);


-- 4. USER FEEDBACK TABLE
CREATE TABLE IF NOT EXISTS public.user_feedback (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    rating INTEGER NOT NULL CHECK (rating >= 1 AND rating <= 5),
    comments TEXT,
    category TEXT NOT NULL DEFAULT 'general', -- 'bug', 'suggestion', 'general'
    created_at TIMESTAMPTZ DEFAULT now()
);

ALTER TABLE public.user_feedback ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can insert own feedback"
    ON public.user_feedback FOR INSERT
    WITH CHECK (auth.uid() = user_id OR user_id IS NULL);

CREATE POLICY "Everyone can read feedback"
    ON public.user_feedback FOR SELECT
    USING (true);
