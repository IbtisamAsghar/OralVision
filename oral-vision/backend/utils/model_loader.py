import torch
import torch.nn as nn
import json
import torchvision.models as tv_models
from ultralytics import YOLO

MODEL_DIR = "models/"

# ── YOLO Models ───────────────────────────────────────────────
def load_yolo():
    """New 359MB DENTEX YOLO — xray detection"""
    return YOLO(MODEL_DIR + "best.pt")

def load_yolo_seg():
    """Segmentation model"""
    return YOLO(MODEL_DIR + "yolov8m-seg.pt")

# ── CBAM (Channel + Spatial Attention) ─────────────────────────
# Must match the training script exactly — layer names/shapes are
# baked into the checkpoint's state_dict keys.
class ChannelAttention(nn.Module):
    def __init__(self, in_planes, reduction=16):
        super().__init__()
        self.avg_pool = nn.AdaptiveAvgPool2d(1)
        self.max_pool = nn.AdaptiveMaxPool2d(1)
        self.mlp = nn.Sequential(
            nn.Conv2d(in_planes, max(in_planes // reduction, 1), 1, bias=False),
            nn.ReLU(inplace=True),
            nn.Conv2d(max(in_planes // reduction, 1), in_planes, 1, bias=False),
        )
        self.sigmoid = nn.Sigmoid()

    def forward(self, x):
        avg_out = self.mlp(self.avg_pool(x))
        max_out = self.mlp(self.max_pool(x))
        return self.sigmoid(avg_out + max_out)

class SpatialAttention(nn.Module):
    def __init__(self, kernel_size=7):
        super().__init__()
        self.conv = nn.Conv2d(2, 1, kernel_size, padding=kernel_size // 2, bias=False)
        self.sigmoid = nn.Sigmoid()

    def forward(self, x):
        avg_out = torch.mean(x, dim=1, keepdim=True)
        max_out, _ = torch.max(x, dim=1, keepdim=True)
        x_cat = torch.cat([avg_out, max_out], dim=1)
        return self.sigmoid(self.conv(x_cat))

class CBAM(nn.Module):
    def __init__(self, channels, reduction=16, spatial_kernel=7):
        super().__init__()
        self.ca = ChannelAttention(channels, reduction)
        self.sa = SpatialAttention(spatial_kernel)

    def forward(self, x):
        x = x * self.ca(x)
        x = x * self.sa(x)
        return x

# ── EfficientNet-B0 + CBAM Oral Photos (NEW) ───────────────────
class EfficientNetCBAM(nn.Module):
    def __init__(self, num_classes, cbam_reduction=16, cbam_kernel=7, dropout=0.3):
        super().__init__()
        base = tv_models.efficientnet_b0(weights=None)  # weights come from checkpoint
        self.features = base.features
        self.cbam = CBAM(1280, cbam_reduction, cbam_kernel)
        self.avgpool = nn.AdaptiveAvgPool2d(1)
        self.classifier = nn.Sequential(
            nn.Dropout(dropout),
            nn.Linear(1280, num_classes),
        )

    def forward(self, x):
        x = self.features(x)
        x = self.cbam(x)
        x = self.avgpool(x)
        x = torch.flatten(x, 1)
        return self.classifier(x)

def load_efficientnet_oral():
    """
    Loads the EfficientNet-B0 + CBAM oral disease classifier.
    Expects:
      models/class_labels_oral.json   -> {"0": "Calculus", "1": "Caries", ...}
      models/efficientnet_oral.pth    -> state_dict from the new CBAM-trained model
    (Same file names as before — only the contents changed. If you used a
    different checkpoint filename when uploading, update the path below.)
    """
    with open(MODEL_DIR + "class_labels_oral.json") as f:
        labels = json.load(f)
    num_classes = len(labels)

    model = EfficientNetCBAM(num_classes=num_classes, cbam_reduction=16, cbam_kernel=7, dropout=0.3)
    model.load_state_dict(torch.load(
        MODEL_DIR + "efficientnet_oral.pth", map_location="cpu"))
    model.eval()
    return model, labels

# ── U-Net Segmentation ────────────────────────────────────────
# Architecture matches the trained checkpoint (large: 64/128/256/512 channels)
class DoubleConv(nn.Module):
    def __init__(self, in_ch, out_ch):
        super().__init__()
        self.net = nn.Sequential(
            nn.Conv2d(in_ch, out_ch, 3, padding=1),
            nn.BatchNorm2d(out_ch), nn.ReLU(inplace=True),
            nn.Conv2d(out_ch, out_ch, 3, padding=1),
            nn.BatchNorm2d(out_ch), nn.ReLU(inplace=True),
        )
    def forward(self, x): return self.net(x)

class UNet(nn.Module):
    def __init__(self):
        super().__init__()
        self.c1 = DoubleConv(3, 64);    self.c2 = DoubleConv(64, 128)
        self.c3 = DoubleConv(128, 256); self.bottleneck = DoubleConv(256, 512)
        self.pool = nn.MaxPool2d(2)
        self.up1 = nn.ConvTranspose2d(512, 256, 2, stride=2); self.c4 = DoubleConv(512, 256)
        self.up2 = nn.ConvTranspose2d(256, 128, 2, stride=2); self.c5 = DoubleConv(256, 128)
        self.up3 = nn.ConvTranspose2d(128, 64,  2, stride=2); self.c6 = DoubleConv(128, 64)
        self.out = nn.Conv2d(64, 1, 1)
    def forward(self, x):
        c1 = self.c1(x)
        c2 = self.c2(self.pool(c1))
        c3 = self.c3(self.pool(c2))
        b  = self.bottleneck(self.pool(c3))
        u1 = self.c4(torch.cat([self.up1(b),  c3], 1))
        u2 = self.c5(torch.cat([self.up2(u1), c2], 1))
        u3 = self.c6(torch.cat([self.up3(u2), c1], 1))
        return torch.sigmoid(self.out(u3))

def load_unet_oral():
    model = UNet()
    model.load_state_dict(torch.load(
        MODEL_DIR + "unet_oral.pth", map_location="cpu"))
    model.eval()
    return model


def load_feature_extractor():
    from utils.oral_model import OralVisionModel
    model = OralVisionModel()
    ckpt = torch.load(MODEL_DIR + "your_improved_feature_extractor.pth", map_location="cpu", weights_only=False)
    model.load_state_dict(ckpt['model_state_dict'])
    model.eval()
    return model


def load_oral_xgboost():
    import joblib
    return joblib.load(MODEL_DIR + "your_improved_xgboost.pkl")


def load_scaler():
    import joblib
    return joblib.load(MODEL_DIR + "your_improved_scaler.pkl")