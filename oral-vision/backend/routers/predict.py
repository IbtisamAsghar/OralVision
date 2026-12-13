from fastapi import APIRouter, File, UploadFile
from PIL import Image
import io
import torch
import numpy as np
import os
import requests
from utils.model_loader import (
    load_yolo, 
    load_feature_extractor, 
    load_oral_xgboost, 
    load_scaler
)

def generate_gemini_report(scan_type: str, disease: str, confidence: float, affected_area: float, risk_level: str) -> str:
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return "Gemini API key is not set. Please set the GEMINI_API_KEY environment variable to generate a detailed medical report."
    
    prompt = f"""
You are an expert dental AI consultant explaining results to a patient. Generate a structured, highly reassuring, and easy-to-understand clinical report for a patient with the following scan results:
- Scan Type: {scan_type.upper()}
- Detected Condition: {disease}
- Confidence Score: {confidence}%
- Affected Area: {affected_area}%
- Assessed Risk Level: {risk_level}

Please structure the report with the following exact headings:
1. Clinical Analysis: Explain the detected condition in simple, non-technical, patient-friendly everyday English. Describe how it affects oral health and what causes it, avoiding complex medical jargon.
2. Symptoms & Presentation: Describe the typical symptoms and signs of this condition that the patient might feel or see in simple, plain language.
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

router = APIRouter()


yolo_model = load_yolo()
feature_extractor = load_feature_extractor()
oral_xgboost = load_oral_xgboost()
scaler = load_scaler()

@router.post("/")
async def predict_disease(file: UploadFile = File(...)):
    contents = await file.read()
    image = Image.open(io.BytesIO(contents)).convert("RGB")
    
    yolo_results = yolo_model(image)
    
    img_tensor = torch.tensor(
        np.array(image.resize((224, 224)))
    ).permute(2, 0, 1).float().unsqueeze(0) / 255.0
    
    with torch.no_grad():
        features = feature_extractor(img_tensor)
        features = features.numpy()
    
    features_scaled = scaler.transform(features)
    prediction = oral_xgboost.predict(features_scaled)
    confidence = oral_xgboost.predict_proba(features_scaled).max()
    
    disease = str(prediction[0])
    affected_area = 0.0 # Placeholder for logic if needed
    risk = "High" if confidence > 0.8 else "Medium"
    gemini_rep = generate_gemini_report("oral", disease, float(confidence), affected_area, risk)
    
    return {
        "disease": disease,
        "confidence": float(confidence),
        "segments": len(yolo_results[0].boxes),
        "gemini_report": gemini_rep
    }