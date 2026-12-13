-- Add ai_notes column to symptom_history if missing (for Gemini reports from backend)
ALTER TABLE public.symptom_history
ADD COLUMN IF NOT EXISTS ai_notes TEXT;
