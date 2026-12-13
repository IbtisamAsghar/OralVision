import os

try:
    import google.generativeai as genai
except ImportError:
    genai = None

MODEL_NAME = "gemini-2.5-flash-lite"


def _get_model():
    if genai is None:
        return None
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return None
    genai.configure(api_key=api_key)
    return genai.GenerativeModel(MODEL_NAME)


def generate_symptom_report(
    symptoms: dict,
    disease: str,
    confidence: float,
    severity: str,
) -> str:
    """Generate a patient-friendly AI report for symptom checker results."""
    if disease == "Healthy" and confidence >= 0.95:
        return (
            "Condition Summary: Based on the symptoms you reported, your oral health "
            "appears to be in good condition with no active signs of common dental issues.\n\n"
            "Recommended Next Steps:\n"
            "1. Continue to maintain excellent daily oral hygiene by brushing twice a day "
            "with fluoride toothpaste and flossing daily.\n"
            "2. Visit your dentist regularly for routine check-ups and cleanings every six months.\n"
            "3. Stay hydrated and limit sugary foods or drinks to protect your tooth enamel.\n\n"
            "Disclaimer: This report is an AI-assisted prediction based on self-reported symptoms. "
            "It is not a formal diagnosis. Always consult a dental professional for direct clinical examinations."
        )

    model = _get_model()
    if model is None:
        return "AI Report generation is unavailable. Please configure GEMINI_API_KEY."

    active_symptoms = [k.replace("_", " ") for k, v in symptoms.items() if v == 1]

    prompt = f"""
    You are an expert AI dental assistant for the application 'OralVision'.
    A patient has reported the following active symptoms: {', '.join(active_symptoms) or 'none'}.

    Our proprietary ML model predicts the condition is '{disease}' with a confidence score of {confidence:.1%} and a clinical severity of '{severity}'.

    Write a warm, empathetic, and patient-friendly report using simple everyday English that any non-medical person can easily understand, avoiding complex medical jargon.
    Include exactly these three sections:
    1. Condition Summary: A brief, simple explanation of the suspected condition in everyday terms.
    2. Recommended Next Steps: Practical, simple home care or advice on when and how urgently they should consult a dentist.
    3. Disclaimer: A strict medical disclaimer stating this is an AI prediction and not a formal diagnosis.

    Keep the report under 200 words. Do not use markdown formatting like asterisks or hashtags, use plain text.
    """

    try:
        response = model.generate_content(prompt)
        return response.text
    except Exception:
        return (
            f"Condition Summary: Based on your symptoms, our ML model predicts a likely condition "
            f"of {disease} with {confidence:.1%} confidence. The clinical severity is considered {severity}.\n\n"
            "Recommended Next Steps:\n"
            "1. Maintain thorough daily oral hygiene (brushing twice daily and flossing).\n"
            "2. Schedule an appointment with a dental professional for a comprehensive examination.\n"
            "3. Avoid self-medicating or neglecting persisting pain or swelling.\n\n"
            "Disclaimer: This report is an AI-assisted prediction based on self-reported symptoms. "
            "It is not a formal medical diagnosis or a substitute for professional clinical advice."
        )


def generate_scan_report(
    scan_type: str,
    disease: str,
    confidence: float,
    affected_area: float,
    risk_level: str,
) -> str:
    """Generate a structured clinical report for oral photo / X-ray scan results."""
    if disease.lower() in ("healthy", "no finding", "normal"):
        return (
            "Clinical Analysis: The scan did not show clear signs of active dental disease.\n\n"
            "Preventive & At-Home Care: Continue brushing twice daily, floss daily, and attend "
            "routine dental check-ups every six months.\n\n"
            "Disclaimer: This is an AI-assisted scan interpretation, not a formal diagnosis."
        )

    model = _get_model()
    if model is None:
        return (
            "Gemini API key is not set. Please set the GEMINI_API_KEY environment variable "
            "to generate a detailed medical report."
        )

    prompt = f"""
    You are an expert dental AI consultant explaining results to a patient. Generate a structured, warm, reassuring, and easy-to-understand clinical report for a patient with the following scan results:
    - Scan Type: {scan_type.upper()}
    - Detected Condition: {disease}
    - Confidence Score: {confidence}%
    - Affected Area: {affected_area}%
    - Assessed Risk Level: {risk_level}

    Please structure the report with the following exact headings:
    1. Clinical Analysis: Explain the detected condition in simple, non-technical everyday English. Describe how it affects oral health and what causes it, avoiding complex medical jargon.
    2. Symptoms & Presentation: Describe the typical symptoms and signs of this condition that the patient might feel or see in simple, plain language.
    3. Treatment Plan Recommendations: Outline typical professional dental treatment options (e.g. professional cleaning, fillings, root canal, or monitoring) in easy-to-understand terms.
    4. Preventive & At-Home Care: Give practical, simple oral hygiene, dietary, and lifestyle recommendations that the patient can do at home to prevent it from getting worse.
    5. Next Steps & Urgency: In plain English, tell the patient clearly and gently when they should book an appointment with a dentist.

    Keep the tone warm, reassuring, and extremely easy for a non-medical person to understand. Avoid dense clinical terminology, and do not use markdown styling like asterisks or hashtags. Return only clean, plain text.
    Keep the report under 250 words.
    """

    try:
        response = model.generate_content(prompt)
        return response.text
    except Exception:
        return (
            f"Clinical Analysis: Based on the scan, the AI detected signs of {disease} with a confidence level of {confidence:.1f}%. "
            f"The affected area is estimated at {affected_area:.1f}% with a risk level assessed as {risk_level}.\n\n"
            "Treatment & Next Steps: It is highly recommended to schedule a dental appointment for a comprehensive clinical examination and proper professional treatment.\n\n"
            "Disclaimer: This report is an AI-assisted prediction based on scan analysis and is not a formal medical diagnosis."
        )



def generate_chat_response(messages: list, system_instruction: str) -> str:
    """Multi-turn chat for the OralVision chatbot."""
    if genai is None:
        return ""
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return ""

    genai.configure(api_key=api_key)
    model = genai.GenerativeModel(
        MODEL_NAME,
        system_instruction=system_instruction,
    )

    history = []
    for msg in messages[:-1]:
        role = "model" if msg.role == "assistant" else "user"
        history.append({"role": role, "parts": [msg.content]})

    last = messages[-1].content if messages else ""
    if not last:
        return ""

    try:
        chat = model.start_chat(history=history)
        response = chat.send_message(last)
        return response.text
    except Exception:
        return ""
