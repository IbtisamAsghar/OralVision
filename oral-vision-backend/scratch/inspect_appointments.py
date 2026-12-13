import os
from supabase import create_client

url = os.getenv("SUPABASE_URL", "https://unrtxrkgopwmnxnuzzbj.supabase.co")
key = os.getenv("SUPABASE_KEY", "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InVucnR4cmtnb3B3bW54bnV6emJqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODAxNDM0OTMsImV4cCI6MjA5NTcxOTQ5M30.WZtt2D69QQ_oVzkejhSWZemrgAL4y0-9Mxs2_E_5nNM")

supabase = create_client(url, key)

columns_to_check = ["id", "patient_id", "dentist_id", "appointment_date", "appointment_time", "notes", "status", "created_at", "appointment_type", "is_video"]
for col in columns_to_check:
    try:
        res = supabase.table("appointments").select(col).limit(1).execute()
        print(f"Column '{col}': EXISTS")
    except Exception as e:
        print(f"Column '{col}': NOT FOUND ({e})")
