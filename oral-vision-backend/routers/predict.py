from fastapi import APIRouter, File, UploadFile, HTTPException, Form
from fastapi.responses import FileResponse
from PIL import Image, ImageDraw, ImageFilter
import io, torch, numpy as np, traceback, base64
from torchvision import transforms
from utils.model_loader import (
    load_yolo,
    load_efficientnet_oral,
    load_unet_oral
)
from services.gemini_services import generate_scan_report as generate_gemini_report
from services.pdf_services import create_scan_pdf

try:
    import cv2
    CV2_AVAILABLE = True
except Exception:
    CV2_AVAILABLE = False

router = APIRouter()
MODELS_LOADED = False
UNET_LOADED   = False
MODEL_ERROR   = ""
UNET_ERROR    = ""
device = torch.device("cuda" if torch.cuda.is_available() else "cpu")

yolo_xray  = None
eff_oral   = None
oral_labels = None
unet_oral  = None
gradcam_oral = None  # Grad-CAM wrapper around eff_oral.cbam, set once model loads

# ── Grad-CAM (hooks into eff_oral.cbam — the post-attention 1280-channel
# feature map produced by the CBAM model). Same method used during training. ──
class GradCAM:
    def __init__(self, model, target_layer):
        self.model = model
        self.activations = None
        self.gradients = None
        self._fwd = target_layer.register_forward_hook(self._save_activation)
        self._bwd = target_layer.register_full_backward_hook(self._save_gradient)

    def _save_activation(self, module, inp, out):
        self.activations = out.detach()

    def _save_gradient(self, module, grad_in, grad_out):
        self.gradients = grad_out[0].detach()

    def generate(self, input_tensor, class_idx):
        self.model.eval()
        output = self.model(input_tensor)
        self.model.zero_grad()
        score = output[:, class_idx]
        score.backward(retain_graph=True)

        gradients = self.gradients[0]
        activations = self.activations[0]
        weights = gradients.mean(dim=(1, 2))

        cam = torch.zeros(activations.shape[1:], dtype=torch.float32, device=activations.device)
        for i, w in enumerate(weights):
            cam += w * activations[i]
        cam = torch.relu(cam)
        cam -= cam.min()
        cam = cam / (cam.max() + 1e-8)
        return cam.cpu().numpy()

try:
    yolo_xray             = load_yolo()
    eff_oral, oral_labels = load_efficientnet_oral()
    eff_oral.to(device)
    eff_oral.eval()
    gradcam_oral = GradCAM(eff_oral, eff_oral.cbam)  # set up Grad-CAM on the loaded model
    MODELS_LOADED = True
except Exception:
    MODEL_ERROR = traceback.format_exc()

try:
    unet_oral = load_unet_oral()
    unet_oral.to(device)
    unet_oral.eval()
    UNET_LOADED = True
except Exception:
    UNET_ERROR = traceback.format_exc()
    print("WARNING: UNet failed to load, highlight overlay will be disabled:\n", UNET_ERROR)

clf_tf = transforms.Compose([
    transforms.Resize((224, 224)),
    transforms.ToTensor(),
    transforms.Normalize([0.485,0.456,0.406],[0.229,0.224,0.225])
])

unet_tf = transforms.Compose([
    transforms.Resize((256, 256)),
    transforms.ToTensor(),
    transforms.Normalize([0.485,0.456,0.406],[0.229,0.224,0.225])
])

# ── IMAGE VALIDATORS ──────────────────────────────────────────────────────────

def _is_likely_oral_image(img: Image.Image) -> tuple[bool, str]:
    arr = np.array(img.convert("RGB")).astype(np.float32)
    h, w, _ = arr.shape
    r, g, b = arr[:,:,0], arr[:,:,1], arr[:,:,2]
    white_mask = (r > 220) & (g > 220) & (b > 220)
    black_mask = (r < 35)  & (g < 35)  & (b < 35)
    if (white_mask.sum() + black_mask.sum()) / (h * w) > 0.45:
        return False, "Image appears to be a screenshot or document, not an oral photo."
    max_rgb = arr.max(axis=2)
    saturation = np.where(max_rgb > 0, (max_rgb - arr.min(axis=2)) / (max_rgb + 1e-6), 0)
    if saturation.mean() < 0.08:
        return False, "Image appears to be greyscale or an X-ray. Use the X-Ray tab for dental X-rays."
    skin_mask = (r > 100) & (r > g * 1.05) & (r > b * 1.1) & (g > 40) & (b > 20)
    if skin_mask.sum() / (h * w) < 0.10:
        return False, "No oral tissue detected. Please upload a clear intraoral photo."
    if arr.mean() < 40:
        return False, "Image is too dark. Please upload a well-lit oral photo."
    return True, ""

def _is_likely_xray_image(img: Image.Image) -> tuple[bool, str]:
    arr = np.array(img.convert("RGB")).astype(np.float32)
    h, w, _ = arr.shape
    r, g, b = arr[:,:,0], arr[:,:,1], arr[:,:,2]
    color_diff = (np.abs(r-g).mean() + np.abs(r-b).mean() + np.abs(g-b).mean()) / 3
    if color_diff > 18:
        return False, "Image appears to be a color photo, not an X-ray. Use the Oral Photo tab instead."
    grey = np.array(img.convert("L")).astype(np.float32)
    if grey.std() < 30:
        return False, "Image has too little contrast to be an X-ray. Please upload a clear dental X-ray."
    if ((grey > 252).sum() + (grey < 3).sum()) / grey.size > 0.55:
        return False, "Image appears to be a screenshot, not a dental X-ray."
    skin_mask = (r > 120) & (r > g * 1.1) & (r > b * 1.15) & (g > 60)
    if skin_mask.sum() / (h * w) > 0.20:
        return False, "Image appears to be a color oral photo. Use the Oral Photo tab instead."
    return True, ""

# ── DISEASE INFO ──────────────────────────────────────────────────────────────

DISEASE_INFO = {
    "calculus": {
        "description": "Calculus (tartar) is hardened plaque that forms on teeth and gum lines. It cannot be removed by brushing alone and requires professional cleaning.",
        "symptoms": "Yellow/brown deposits on teeth, gum irritation, bad breath",
        "treatment": "Professional dental scaling and polishing",
        "urgency": "Within 1 month",
        "recommendation": "Professional dental scaling required. Improve brushing and flossing routine.",
    },
    "caries": {
        "description": "Dental caries (cavities) is tooth decay caused by bacterial acid erosion of tooth enamel.",
        "symptoms": "Tooth sensitivity, visible holes, pain when eating sweet/hot/cold foods",
        "treatment": "Dental filling or crown depending on severity",
        "urgency": "Within 2 weeks",
        "recommendation": "Schedule a dental appointment for filling evaluation. Avoid sugary foods and brush twice daily with fluoride toothpaste.",
    },
    "gingivitis": {
        "description": "Gingivitis is early-stage gum disease caused by plaque buildup along the gum line.",
        "symptoms": "Red, swollen, bleeding gums especially when brushing",
        "treatment": "Professional cleaning, improved oral hygiene",
        "urgency": "Within 2 weeks",
        "recommendation": "Improve oral hygiene. Professional cleaning and antiseptic mouthwash recommended.",
    },
    "hypodontia": {
        "description": "Hypodontia is a condition where one or more teeth are congenitally missing.",
        "symptoms": "Visible gaps in teeth, misaligned surrounding teeth",
        "treatment": "Dental implants, bridges, or dentures",
        "urgency": "Consult within 1 month",
        "recommendation": "Consult a dentist about tooth replacement options such as implants or bridges.",
    },
    "mouth_ulcer": {
        "description": "Mouth ulcers are painful sores that appear on the mucous membranes inside the mouth.",
        "symptoms": "Round white/yellow sores with red border, pain when eating or talking",
        "treatment": "Antiseptic mouthwash, avoid spicy foods, topical gel if severe",
        "urgency": "If persists beyond 2 weeks, see a dentist immediately",
        "recommendation": "Avoid spicy foods. Consult a dentist if ulcer persists beyond 2 weeks.",
    },
    "tooth_discoloration": {
        "description": "Tooth discoloration refers to staining or color changes in teeth caused by food, drinks, or medication.",
        "symptoms": "Yellow, brown or grey tinge on tooth surface",
        "treatment": "Professional whitening, veneers, or improved oral hygiene",
        "urgency": "Non-urgent, consult within 3 months",
        "recommendation": "Professional cleaning or whitening may help. Reduce tea, coffee and tobacco.",
    },
    "crown": {
        "description": "A dental crown is a cap placed over a damaged tooth.",
        "symptoms": "N/A - existing restoration detected",
        "treatment": "Monitor for cracks or wear, replace if damaged",
        "urgency": "Routine checkup",
        "recommendation": "Crown detected. Consult your dentist for evaluation and maintenance.",
    },
    "filling": {
        "description": "A dental filling is a restorative material used to repair cavities.",
        "symptoms": "N/A - existing restoration detected",
        "treatment": "Monitor for wear, replace when needed",
        "urgency": "Routine checkup",
        "recommendation": "Existing filling detected. Monitor for wear and consult dentist regularly.",
    },
    "implant": {
        "description": "A dental implant is an artificial tooth root placed in the jaw.",
        "symptoms": "N/A - implant detected",
        "treatment": "Maintain regular cleaning and checkups",
        "urgency": "Routine checkup",
        "recommendation": "Implant detected. Maintain regular dental checkups for implant health.",
    },
    "malaligned": {
        "description": "Malalignment refers to teeth that are not properly positioned in the jaw.",
        "symptoms": "Crooked teeth, difficulty chewing, jaw pain",
        "treatment": "Orthodontic treatment (braces or aligners)",
        "urgency": "Consult within 1 month",
        "recommendation": "Malaligned teeth detected. Consult an orthodontist for correction options.",
    },
    "missing": {
        "description": "Missing teeth can affect chewing, speech and cause surrounding teeth to shift.",
        "symptoms": "Visible gap, difficulty chewing",
        "treatment": "Implant, bridge or partial denture",
        "urgency": "Consult within 1 month",
        "recommendation": "Missing teeth detected. Consult a dentist about implants or dentures.",
    },
    "periapical": {
        "description": "A periapical lesion is an infection or abscess at the root tip of a tooth.",
        "symptoms": "Severe toothache, sensitivity, swelling, fever in some cases",
        "treatment": "Root canal treatment or extraction",
        "urgency": "URGENT - within 48 hours",
        "recommendation": "Periapical lesion detected. Root canal treatment may be required urgently.",
    },
    "impacted": {
        "description": "An impacted tooth cannot erupt properly due to lack of space.",
        "symptoms": "Pain, swelling, difficulty opening mouth",
        "treatment": "Surgical extraction by oral surgeon",
        "urgency": "Within 1 week",
        "recommendation": "Impacted tooth detected. Consult an oral surgeon for extraction evaluation.",
    },
    "bone loss": {
        "description": "Bone loss around teeth indicates advanced periodontal disease.",
        "symptoms": "Loose teeth, receding gums, bad breath",
        "treatment": "Periodontal therapy, possible surgery",
        "urgency": "URGENT - within 1 week",
        "recommendation": "Bone loss detected. Seek periodontal care immediately to prevent tooth loss.",
    },
    "fracture": {
        "description": "A tooth fracture is a crack or break in the tooth structure.",
        "symptoms": "Sharp pain when biting, sensitivity, visible crack",
        "treatment": "Bonding, crown, or extraction depending on severity",
        "urgency": "URGENT - within 48 hours",
        "recommendation": "Tooth fracture detected. Visit a dentist immediately for treatment.",
    },
    "cyst": {
        "description": "A dental cyst is a fluid-filled sac around tooth roots or impacted teeth.",
        "symptoms": "Swelling, pain, may be asymptomatic in early stages",
        "treatment": "Surgical removal",
        "urgency": "URGENT - within 1 week",
        "recommendation": "Cyst detected. Immediate dental evaluation and possible surgical removal required.",
    },
    "root resorption": {
        "description": "Root resorption is the loss of tooth root structure.",
        "symptoms": "May be asymptomatic, detected on X-ray",
        "treatment": "Root canal or extraction depending on severity",
        "urgency": "Within 1 week",
        "recommendation": "Root resorption detected. Consult a dentist immediately for evaluation.",
    },
    "attrition": {
        "description": "Attrition is the wearing down of tooth surfaces due to tooth-to-tooth contact.",
        "symptoms": "Flattened teeth, sensitivity, jaw pain",
        "treatment": "Night guard, dental restorations",
        "urgency": "Within 1 month",
        "recommendation": "Tooth attrition detected. Use a night guard and consult your dentist.",
    },
    "default": {
        "description": "Dental condition detected on scan.",
        "symptoms": "See a dentist for detailed evaluation",
        "treatment": "Professional dental consultation required",
        "urgency": "Within 1 month",
        "recommendation": "Consult a qualified dentist for proper diagnosis and treatment planning.",
    }
}

def _get_disease_info(disease: str) -> dict:
    d = disease.lower().replace(" ", "_")
    for key in DISEASE_INFO:
        if key in d or d in key:
            return DISEASE_INFO[key]
    return DISEASE_INFO["default"]

def _risk_level(confidence: float, disease: str) -> str:
    d = disease.lower()
    if any(x in d for x in ("cyst","abscess","cancer","periapical","bone loss","fracture")):
        return "High"
    if confidence >= 75 or any(x in d for x in ("impacted","root resorption","missing","malaligned","caries","ulcer")):
        return "Medium"
    return "Low"

def _prepare_image(raw: bytes) -> Image.Image:
    img = Image.open(io.BytesIO(raw)).convert("RGB")
    max_side = 1024
    if max(img.size) > max_side:
        img.thumbnail((max_side, max_side), Image.Resampling.LANCZOS)
    return img

def _image_to_base64(img: Image.Image) -> str:
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=90)
    return base64.b64encode(buf.getvalue()).decode("utf-8")

# ── numeric coercion helpers (avoid numpy.int64 / float32 JSON errors) ────────

def _i(v) -> int:
    return int(v)

def _f(v) -> float:
    return float(v)

# ── XRAY: heatmap highlight inside bounding box ───────────────────────────────

def _draw_xray_highlight(img: Image.Image, box_xyxy) -> Image.Image:
    """
    Draws a heatmap-style highlight inside the detected bounding box on an X-ray.
    Uses a radial gradient (hot center, fading outward) in red/orange tones,
    plus a clean border rectangle around it.
    """
    out = np.array(img.convert("RGB")).astype(np.float32)
    h, w = out.shape[:2]

    x1, y1, x2, y2 = [int(float(v)) for v in box_xyxy]
    x1, y1 = max(0, x1), max(0, y1)
    x2, y2 = min(w, x2), min(h, y2)

    if x2 <= x1 or y2 <= y1:
        return img

    cx = (x1 + x2) / 2.0
    cy = (y1 + y2) / 2.0
    rx = (x2 - x1) / 2.0
    ry = (y2 - y1) / 2.0

    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    dist = np.sqrt(((xx - cx) / (rx + 1e-6))**2 + ((yy - cy) / (ry + 1e-6))**2)

    heat = np.clip(1.0 - dist, 0.0, 1.0)

    box_mask = np.zeros((h, w), dtype=np.float32)
    box_mask[y1:y2, x1:x2] = 1.0
    heat = heat * box_mask

    def jet(v):
        r_ = np.clip(1.5 - np.abs(4.0 * v - 3.0), 0, 1)
        g_ = np.clip(1.5 - np.abs(4.0 * v - 2.0), 0, 1)
        b_ = np.clip(1.5 - np.abs(4.0 * v - 1.0), 0, 1)
        return (r_ * 255), (g_ * 255), (b_ * 255)

    hr, hg, hb = jet(heat)
    alpha = heat * 0.55

    out[:,:,0] = np.clip(out[:,:,0] * (1 - alpha) + hr * alpha, 0, 255)
    out[:,:,1] = np.clip(out[:,:,1] * (1 - alpha) + hg * alpha, 0, 255)
    out[:,:,2] = np.clip(out[:,:,2] * (1 - alpha) + hb * alpha, 0, 255)

    result = Image.fromarray(out.astype(np.uint8))

    draw = ImageDraw.Draw(result)
    line_w = max(2, int(min(w, h) * 0.006))
    draw.rectangle([x1, y1, x2, y2], outline=(255, 50, 50), width=line_w)

    corner = max(10, int(min(x2-x1, y2-y1) * 0.15))
    c = (255, 80, 80)
    lw = line_w + 1
    draw.line([(x1, y1), (x1+corner, y1)], fill=c, width=lw)
    draw.line([(x1, y1), (x1, y1+corner)], fill=c, width=lw)
    draw.line([(x2, y1), (x2-corner, y1)], fill=c, width=lw)
    draw.line([(x2, y1), (x2, y1+corner)], fill=c, width=lw)
    draw.line([(x1, y2), (x1+corner, y2)], fill=c, width=lw)
    draw.line([(x1, y2), (x1, y2-corner)], fill=c, width=lw)
    draw.line([(x2, y2), (x2-corner, y2)], fill=c, width=lw)
    draw.line([(x2, y2), (x2, y2-corner)], fill=c, width=lw)

    return result

# ── ORAL: UNet mask — used ONLY to compute affected_area (no longer displayed) ─

def _unet_affected_area(mask_prob: np.ndarray, w: int, h: int, threshold: float = 0.45) -> float:
    """
    Computes affected-area percentage from the UNet mask (cleaned with
    morphology + connected-component filtering), without producing any
    overlay image. The mask itself is no longer drawn on screen — Grad-CAM
    is used for that — but this keeps affected_area meaningful.
    """
    mask_pil = Image.fromarray((mask_prob * 255).astype(np.uint8))
    mask_pil = mask_pil.resize((w, h), Image.BICUBIC)
    mask_resized = np.array(mask_pil).astype(np.float32) / 255.0

    binary_mask = (mask_resized > threshold).astype(np.uint8)
    if binary_mask.sum() == 0:
        return 0.0

    if CV2_AVAILABLE:
        kernel = np.ones((5, 5), np.uint8)
        binary_mask = cv2.morphologyEx(binary_mask, cv2.MORPH_OPEN, kernel)
        binary_mask = cv2.morphologyEx(binary_mask, cv2.MORPH_CLOSE, kernel)

        num_labels, labels, stats, _ = cv2.connectedComponentsWithStats(binary_mask, connectivity=8)
        min_area = 0.003 * w * h
        cleaned = np.zeros_like(binary_mask)
        for i in range(1, num_labels):
            if stats[i, cv2.CC_STAT_AREA] >= min_area:
                cleaned[labels == i] = 1
        binary_mask = cleaned

    if binary_mask.sum() == 0:
        return 0.0

    affected_pct = round(100.0 * _f(binary_mask.sum()) / (w * h), 2)
    if affected_pct > 60.0:
        return 0.0
    return affected_pct

# ── ORAL Grad-CAM overlay (now the primary visual for oral scans) ────────────

def _overlay_gradcam(img: Image.Image, cam: np.ndarray, alpha: float = 0.45) -> Image.Image:
    """
    Overlays a Grad-CAM heatmap (from eff_oral.cbam) on the oral image.
    """
    w, h = img.size
    cam_uint8 = (cam * 255).astype(np.uint8)
    cam_resized = np.array(Image.fromarray(cam_uint8).resize((w, h), Image.BILINEAR)).astype(np.float32) / 255.0

    def jet(v):
        r_ = np.clip(1.5 - np.abs(4.0 * v - 3.0), 0, 1)
        g_ = np.clip(1.5 - np.abs(4.0 * v - 2.0), 0, 1)
        b_ = np.clip(1.5 - np.abs(4.0 * v - 1.0), 0, 1)
        return (r_ * 255), (g_ * 255), (b_ * 255)

    hr, hg, hb = jet(cam_resized)
    base = np.array(img.convert("RGB")).astype(np.float32)
    result = base.copy()

    result[:,:,0] = np.clip(base[:,:,0]*(1-alpha) + hr*alpha, 0, 255)
    result[:,:,1] = np.clip(base[:,:,1]*(1-alpha) + hg*alpha, 0, 255)
    result[:,:,2] = np.clip(base[:,:,2]*(1-alpha) + hb*alpha, 0, 255)

    return Image.fromarray(result.astype(np.uint8))

def _build_scan_response(scan_type: str, result: dict) -> dict:
    ai_report = generate_gemini_report(
        scan_type,
        result["disease"],
        result["confidence"],
        result["affected_area"],
        result["risk_level"],
    )
    return {
        **result,
        "ai_report": ai_report,
        "gemini_report": ai_report,
    }


def _run_xray(img: Image.Image) -> dict:
    results = yolo_xray(img, verbose=False)
    class_names = results[0].names
    disease = "Healthy"
    confidence = 85.0
    annotated = img
    bboxes = []
    affected_area = 0.0

    if results[0].boxes is not None and len(results[0].boxes) > 0:
        best_box = max(results[0].boxes, key=lambda b_: float(b_.conf[0]))
        confidence = round(_f(best_box.conf[0]) * 100, 2)
        class_id = _i(best_box.cls[0])
        disease = class_names.get(class_id, f"Class_{class_id}")

        xyxy = best_box.xyxy[0].tolist()
        annotated = _draw_xray_highlight(img, xyxy)
        x1, y1, x2, y2 = xyxy
        affected_area = round(100.0 * ((x2 - x1) * (y2 - y1)) / (img.width * img.height), 2)
        bboxes = [{
            "x1": round(x1, 1), "y1": round(y1, 1),
            "x2": round(x2, 1), "y2": round(y2, 1),
            "label": disease,
            "confidence": confidence,
        }]
    else:
        raise HTTPException(
            status_code=400,
            detail="No dental findings detected. Please upload a clear dental X-ray image.",
        )

    info = _get_disease_info(disease)
    risk = _risk_level(confidence, disease)
    return {
        "disease": disease,
        "confidence": confidence,
        "affected_area": affected_area,
        "risk_level": risk,
        "description": info["description"],
        "symptoms": info["symptoms"],
        "treatment": info["treatment"],
        "urgency": info["urgency"],
        "recommendation": info["recommendation"],
        "image_width": _i(img.width),
        "image_height": _i(img.height),
        "bboxes": bboxes,
        "annotated_image": _image_to_base64(annotated),
    }


def _run_oral(img: Image.Image) -> dict:
    t = clf_tf(img).unsqueeze(0).to(device)
    with torch.no_grad():
        probs = torch.softmax(eff_oral(t), dim=1)[0]

    top1 = _f(probs.max())
    top2 = _f(probs.topk(2).values[1])
    if top1 < 0.45 or (top1 - top2) < 0.10:
        raise HTTPException(
            status_code=400,
            detail="Could not confidently identify an oral condition. Please upload a clearer intraoral photo.",
        )

    idx = _i(probs.argmax().item())
    confidence = round(top1 * 100, 2)
    disease = (
        oral_labels.get(str(idx), f"Class_{idx}")
        if isinstance(oral_labels, dict)
        else oral_labels[idx]
    )

    affected_area = 0.0
    if UNET_LOADED:
        u_in = unet_tf(img).unsqueeze(0).to(device)
        with torch.no_grad():
            mask_prob = unet_oral(u_in)[0, 0].cpu().numpy()
        affected_area = _unet_affected_area(mask_prob, img.width, img.height, threshold=0.45)

    annotated = img
    gradcam_image_b64 = None
    if gradcam_oral is not None:
        try:
            cam = gradcam_oral.generate(t, class_idx=idx)
            gradcam_img = _overlay_gradcam(img, cam)
            gradcam_image_b64 = _image_to_base64(gradcam_img)
            annotated = gradcam_img
        except Exception:
            gradcam_image_b64 = None
            annotated = img

    info = _get_disease_info(disease)
    risk = _risk_level(confidence, disease)
    return {
        "disease": disease,
        "confidence": confidence,
        "affected_area": affected_area,
        "risk_level": risk,
        "description": info["description"],
        "symptoms": info["symptoms"],
        "treatment": info["treatment"],
        "urgency": info["urgency"],
        "recommendation": info["recommendation"],
        "image_width": _i(img.width),
        "image_height": _i(img.height),
        "bboxes": [],
        "annotated_image": _image_to_base64(annotated),
        "gradcam_image": gradcam_image_b64,
    }


def _process_scan(scan_type: str, img: Image.Image) -> dict:
    """Run ML prediction and attach Gemini ai_report (same flow as symptom checker)."""
    normalized = scan_type.lower().strip()
    if normalized == "xray":
        valid, reason = _is_likely_xray_image(img)
        if not valid:
            raise HTTPException(status_code=400, detail=reason)
        return _build_scan_response("xray", _run_xray(img))
    if normalized == "oral":
        valid, reason = _is_likely_oral_image(img)
        if not valid:
            raise HTTPException(status_code=400, detail=reason)
        return _build_scan_response("oral", _run_oral(img))
    raise HTTPException(status_code=400, detail="scan_type must be 'oral' or 'xray'")


def _scan_pdf_from_result(scan_type: str, result: dict, image_bytes: bytes = None) -> str:
    return create_scan_pdf(
        scan_type,
        result["disease"],
        result["confidence"],
        result["risk_level"],
        result["affected_area"],
        result["ai_report"],
        image_bytes=image_bytes,
    )

# ── ROUTES ────────────────────────────────────────────────────────────────────


@router.get("/status")
async def model_status():
    if not MODELS_LOADED:
        return {"status": "error", "detail": MODEL_ERROR}
    return {
        "status": "ok",
        "device": str(device),
        "oral_labels": oral_labels,
        "cv2_available": CV2_AVAILABLE,
        "unet_loaded": UNET_LOADED,
        "unet_error": None if UNET_LOADED else UNET_ERROR,
        "gradcam_loaded": gradcam_oral is not None,
    }

@router.post("/xray")
async def predict_xray(file: UploadFile = File(...)):
    if not MODELS_LOADED:
        raise HTTPException(status_code=503, detail=MODEL_ERROR)
    try:
        raw = await file.read()
        img = _prepare_image(raw)
        return _process_scan("xray", img)
    except HTTPException:
         raise
    except Exception:
        raise HTTPException(status_code=500, detail=traceback.format_exc())

@router.post("/oral")
async def predict_oral(file: UploadFile = File(...)):
    if not MODELS_LOADED:
        raise HTTPException(status_code=503, detail=MODEL_ERROR)
    try:
        raw = await file.read()
        img = _prepare_image(raw)
        return _process_scan("oral", img)
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(status_code=500, detail=traceback.format_exc())


@router.post("/pdf")
async def download_scan_pdf(
    file: UploadFile = File(...),
    scan_type: str = Form(...),
):
    """Generate a downloadable PDF for oral or X-ray scan (same logic as POST /oral or /xray)."""
    if not MODELS_LOADED:
        raise HTTPException(status_code=503, detail=MODEL_ERROR)
    try:
        raw = await file.read()
        img = _prepare_image(raw)
        result = _process_scan(scan_type, img)
        pdf_path = _scan_pdf_from_result(scan_type.lower().strip(), result, raw)
        filename = (
            "OralVision_XRay_Report.pdf"
            if scan_type.lower().strip() == "xray"
            else "OralVision_Oral_Scan_Report.pdf"
        )
        return FileResponse(
            pdf_path,
            media_type="application/pdf",
            filename=filename,
        )
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(status_code=500, detail=traceback.format_exc())