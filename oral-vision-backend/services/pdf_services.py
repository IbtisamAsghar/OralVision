from fpdf import FPDF
import tempfile
import os


def _write_report_body(pdf: FPDF, ai_report: str) -> None:
    pdf.set_font("Helvetica", "B", 12)
    pdf.cell(0, 10, txt="Detailed AI Assessment:")
    pdf.ln(10)
    pdf.set_font("Helvetica", "", 11)
    clean_report = ai_report.encode("latin-1", "replace").decode("latin-1")
    pdf.multi_cell(0, 8, txt=clean_report)


def create_pdf(disease: str, confidence: float, severity: str, ai_report: str) -> str:
    """Build an OralVision symptom assessment PDF and return the temp file path."""
    pdf = FPDF()
    pdf.add_page()

    pdf.set_font("Helvetica", "B", 16)
    pdf.cell(0, 10, txt="OralVision - AI Symptom Assessment Report", align="C")
    pdf.ln(15)

    pdf.set_font("Helvetica", "B", 12)
    pdf.cell(0, 10, txt=f"Predicted Condition: {disease}")
    pdf.ln(8)
    pdf.cell(0, 10, txt=f"Severity Level: {severity}")
    pdf.ln(8)
    pdf.cell(0, 10, txt=f"AI Confidence Score: {confidence:.1%}")
    pdf.ln(15)

    _write_report_body(pdf, ai_report)

    temp_dir = tempfile.gettempdir()
    file_path = os.path.join(temp_dir, f"oralvision_symptom_{os.urandom(4).hex()}.pdf")
    pdf.output(file_path)
    return file_path


def create_scan_pdf(
    scan_type: str,
    disease: str,
    confidence: float,
    severity: str,
    affected_area: float,
    ai_report: str,
    image_bytes: bytes = None,
) -> str:
    """Build an OralVision scan assessment PDF (oral photo or X-ray)."""
    pdf = FPDF()
    pdf.add_page()

    scan_label = "X-Ray" if scan_type.lower() == "xray" else "Oral Photo"
    pdf.set_font("Helvetica", "B", 16)
    pdf.cell(0, 10, txt=f"OralVision - AI {scan_label} Assessment Report", align="C")
    pdf.ln(15)

    temp_dir = tempfile.gettempdir()
    img_temp_path = None

    if image_bytes:
        try:
            img_temp_path = os.path.join(temp_dir, f"scan_img_{os.urandom(4).hex()}.jpg")
            with open(img_temp_path, "wb") as f:
                f.write(image_bytes)
            # Embed image (max width 120mm)
            pdf.image(img_temp_path, x=45, w=120)
            pdf.ln(10)
        except Exception as e:
            print(f"Warning: Failed to embed image in PDF: {e}")

    pdf.set_font("Helvetica", "B", 12)
    pdf.cell(0, 10, txt=f"Predicted Condition: {disease}")
    pdf.ln(8)
    pdf.cell(0, 10, txt=f"Risk Level: {severity}")
    pdf.ln(8)
    pdf.cell(0, 10, txt=f"AI Confidence Score: {confidence:.1f}%")
    pdf.ln(8)
    pdf.cell(0, 10, txt=f"Affected Area: {affected_area:.1f}%")
    pdf.ln(15)

    _write_report_body(pdf, ai_report)

    file_path = os.path.join(temp_dir, f"oralvision_{scan_type}_{os.urandom(4).hex()}.pdf")
    pdf.output(file_path)

    if img_temp_path and os.path.exists(img_temp_path):
        try:
            os.remove(img_temp_path)
        except Exception:
            pass

    return file_path

