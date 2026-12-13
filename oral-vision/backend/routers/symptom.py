import os
import joblib
import numpy as np
from fastapi import APIRouter
from pydantic import BaseModel, Field

router = APIRouter()

def generate_gemini_symptom_report(disease: str, confidence: float, risk_level: str, reported_symptoms: list) -> str:
    import requests
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return "Gemini API key is not set. Please set the GEMINI_API_KEY environment variable to generate a detailed medical report."
    
    symptoms_str = ", ".join([s.replace("_", " ").title() for s in reported_symptoms]) if reported_symptoms else "None"
    
    prompt = f"""
You are an expert dental AI consultant explaining results to a patient. Generate a structured, highly reassuring, and easy-to-understand clinical report for a patient based on their checked symptoms:
- Reported Symptoms: {symptoms_str}
- Suspected Condition: {disease}
- AI Confidence Score: {confidence}%
- Assessed Risk Level: {risk_level}

Please structure the report with the following exact headings:
1. Clinical Analysis: Explain the suspected condition and how it relates to the symptoms checked in simple, non-technical, patient-friendly everyday English. Avoid complex medical jargon.
2. Symptoms & Presentation: Describe the typical symptoms and signs of this condition in plain language, helping the patient understand what to look out for.
3. Treatment Plan Recommendations: Outline typical professional dental treatment options (e.g. professional cleaning, fillings, root canal, or monitoring) in easy-to-understand terms.
4. Preventive & At-Home Care: Give practical, simple oral hygiene, dietary, and lifestyle recommendations that the patient can do at home to prevent it from getting worse.
5. Next Steps & Urgency: In plain English, tell the patient clearly and gently when they should book an appointment with a dentist.

Keep the tone warm, reassuring, and extremely easy for a non-medical person to understand. Avoid dense clinical terminology, and do not use markdown styling like asterisks or hashtags. Return only clean, plain text.
"""
    try:
        url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-1.5-flash:generateContent?key={api_key}"
        headers = {
            "Content-Type": "application/json"
        }
        data = {
            "contents": [{
                "parts": [{
                    "text": prompt
                }]
            }]
        }
        response = requests.post(url, json=data, headers=headers, timeout=15)
        if response.status_code == 200:
            res_json = response.json()
            text = res_json['candidates'][0]['content']['parts'][0]['text']
            return text
        else:
            return f"Gemini API returned error code {response.status_code}: {response.text}"
    except Exception as e:
        return f"Failed to contact Gemini API: {str(e)}"

MODEL_DIR = os.path.join(os.path.dirname(os.path.dirname(__file__)), "models", "symptom")

symptom_model = None
scaler = None
label_encoder = None
_models_loaded = False


def _load_models():
    global symptom_model, scaler, label_encoder, _models_loaded
    if _models_loaded:
        return symptom_model is not None
    _models_loaded = True
    try:
        symptom_model = joblib.load(os.path.join(MODEL_DIR, "best_model.pkl"))
        scaler = joblib.load(os.path.join(MODEL_DIR, "scaler.pkl"))
        label_encoder = joblib.load(
            os.path.join(MODEL_DIR, "symptom_label_encoder.pkl")
        )
        return True
    except (FileNotFoundError, OSError):
        return False


FEATURE_ORDER = [
    "toothache",
    "hot_cold_sensitivity",
    "swollen_gums",
    "bleeding_gums",
    "bad_breath",
    "white_patches",
    "loose_teeth",
    "fever",
    "jaw_swelling",
    "pain_when_chewing",
    "mouth_sores",
]

RECOMMENDATIONS = {
    "Dental Caries (Cavity)": "Avoid sugary foods, brush twice daily with fluoride toothpaste, and schedule a dental filling as soon as possible.",
    "Gingivitis": "Improve oral hygiene, use antiseptic mouthwash, and visit a dentist for professional cleaning.",
    "Periodontitis": "Seek immediate periodontal care. Advanced gum disease can lead to tooth loss if untreated.",
    "Oral Candidiasis (Thrush)": "Consult a dentist or physician. Antifungal treatment may be required.",
    "Tooth Abscess": "Urgent dental care needed. An abscess can spread infection — contact a dentist immediately.",
    "Mouth Ulcers (Canker Sores)": "Use a soft-bristled brush, avoid spicy foods, and monitor for persistent ulcers beyond 2 weeks.",
    "Healthy": "Maintain good oral hygiene and schedule regular dental check-ups every 6 months.",
}


class SymptomInput(BaseModel):
    toothache: int = Field(0, ge=0, le=1)
    hot_cold_sensitivity: int = Field(0, ge=0, le=1)
    swollen_gums: int = Field(0, ge=0, le=1)
    bleeding_gums: int = Field(0, ge=0, le=1)
    bad_breath: int = Field(0, ge=0, le=1)
    white_patches: int = Field(0, ge=0, le=1)
    loose_teeth: int = Field(0, ge=0, le=1)
    fever: int = Field(0, ge=0, le=1)
    jaw_swelling: int = Field(0, ge=0, le=1)
    pain_when_chewing: int = Field(0, ge=0, le=1)
    mouth_sores: int = Field(0, ge=0, le=1)


def _risk_level(confidence: float, symptom_count: int, disease: str) -> str:
    if disease == "Healthy":
        return "Low"
    if confidence >= 0.85 or symptom_count >= 4:
        return "High"
    if confidence >= 0.65 or symptom_count >= 2:
        return "Medium"
    return "Low"


def _rule_based_analysis(payload: dict) -> dict:
    """Fallback when ML models are not trained yet."""
    count = sum(payload.values())
    s = payload

    if count == 0:
        disease, confidence = "Healthy", 0.5
    elif s["fever"] and (s["jaw_swelling"] or s["toothache"]):
        disease, confidence = "Tooth Abscess", 0.88
    elif s["white_patches"]:
        disease, confidence = "Oral Candidiasis (Thrush)", 0.82
    elif s["loose_teeth"] and (s["bleeding_gums"] or s["swollen_gums"]):
        disease, confidence = "Periodontitis", 0.85
    elif s["bleeding_gums"] or s["swollen_gums"]:
        disease, confidence = "Gingivitis", 0.78
    elif s["mouth_sores"] and count <= 2:
        disease, confidence = "Mouth Ulcers (Canker Sores)", 0.72
    elif s["toothache"] or s["hot_cold_sensitivity"] or s["pain_when_chewing"]:
        disease, confidence = "Dental Caries (Cavity)", 0.80
    elif count <= 1:
        disease, confidence = "Healthy", 0.60
    else:
        disease, confidence = "Gingivitis", 0.70

    risk = _risk_level(confidence, count, disease)
    reported = [k for k, v in payload.items() if v == 1]
    gemini_rep = generate_gemini_symptom_report(disease, float(confidence * 100), risk, reported)
    return {
        "predicted_disease": disease,
        "confidence": round(confidence, 4),
        "risk_level": risk,
        "recommendation": RECOMMENDATIONS.get(
            disease,
            "Please consult a certified dentist for a proper clinical examination.",
        ),
        "symptoms_reported": count,
        "source": "rule_based",
        "gemini_report": gemini_rep,
        "ai_report": gemini_rep
    }


@router.post("/")
async def check_symptom(data: SymptomInput):
    payload = data.model_dump()
    symptom_count = sum(payload.values())

    if not _load_models():
        return _rule_based_analysis(payload)

    features = np.array([[payload[key] for key in FEATURE_ORDER]])
    features_scaled = scaler.transform(features)

    prediction = symptom_model.predict(features_scaled)
    proba = symptom_model.predict_proba(features_scaled)
    confidence = float(proba.max())
    disease = label_encoder.inverse_transform(prediction)[0]

    risk = _risk_level(confidence, symptom_count, disease)
    recommendation = RECOMMENDATIONS.get(
        disease,
        "Please consult a certified dentist for a proper clinical examination.",
    )
    reported = [k for k, v in payload.items() if v == 1]
    gemini_rep = generate_gemini_symptom_report(disease, float(confidence * 100), risk, reported)

    return {
        "predicted_disease": disease,
        "confidence": round(confidence, 4),
        "risk_level": risk,
        "recommendation": recommendation,
        "symptoms_reported": symptom_count,
        "source": "ml",
        "gemini_report": gemini_rep,
        "ai_report": gemini_rep
    }
