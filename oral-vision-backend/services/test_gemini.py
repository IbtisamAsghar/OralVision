"""Quick script to verify GEMINI_API_KEY and list available models."""
import os
from pathlib import Path

from dotenv import load_dotenv

# Load env from backend root (.env lives next to main.py)
load_dotenv(dotenv_path=Path(__file__).resolve().parent.parent / ".env")

try:
    import google.generativeai as genai
except ImportError:
    print("Install google-generativeai: pip install google-generativeai")
    raise SystemExit(1)

api_key = os.getenv("GEMINI_API_KEY")
if not api_key:
    print("No API key found. Set GEMINI_API_KEY in oral-vision-backend/.env")
    raise SystemExit(1)

genai.configure(api_key=api_key)

print("Listing available models...")
try:
    for model in genai.list_models():
        if "generateContent" in model.supported_generation_methods:
            print(model.name)
except Exception as e:
    print(f"Error listing models: {e}")
    raise SystemExit(1)

print("\nTesting gemini-2.5-flash-lite...")
try:
    m = genai.GenerativeModel("gemini-2.5-flash-lite")
    r = m.generate_content("Reply with exactly: OralVision Gemini OK")
    print(r.text)
except Exception as e:
    print(f"Generate test failed: {e}")
    raise SystemExit(1)
