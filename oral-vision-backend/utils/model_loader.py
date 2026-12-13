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

# ── CBAM (Convolutional Block Attention Module) ────────────────
# Matches checkpoint keys: cbam.ca.mlp.0.weight, cbam.ca.mlp.2.weight, cbam.sa.conv.weight

class ChannelAttention(nn.Module):
    def __init__(self, channels, reduction=16):
        super().__init__()
        self.avg_pool = nn.AdaptiveAvgPool2d(1)
        self.max_pool = nn.AdaptiveMaxPool2d(1)
        self.mlp = nn.Sequential(
            nn.Conv2d(channels, channels // reduction, 1, bias=False),
            nn.ReLU(inplace=True),
            nn.Conv2d(channels // reduction, channels, 1, bias=False),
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
        x2 = torch.cat([avg_out, max_out], dim=1)
        return self.sigmoid(self.conv(x2))

class CBAM(nn.Module):
    def __init__(self, channels, reduction=16, kernel_size=7):
        super().__init__()
        self.ca = ChannelAttention(channels, reduction)
        self.sa = SpatialAttention(kernel_size)

    def forward(self, x):
        x = x * self.ca(x)
        x = x * self.sa(x)
        return x

# ── EfficientNet-B0 + CBAM Oral Photos ──────────────────────────
# Matches checkpoint: features.* (backbone), cbam.* (attention block),
# classifier.1 = single Linear(1280 -> num_classes), no classifier.4

class EfficientNetCBAM(nn.Module):
    def __init__(self, num_classes):
        super().__init__()
        base = tv_models.efficientnet_b0(weights=None)
        self.features = base.features
        self.cbam = CBAM(1280)
        self.avgpool = base.avgpool
        self.classifier = nn.Sequential(
            nn.Dropout(0.2, inplace=True),
            nn.Linear(1280, num_classes),
        )

    def forward(self, x):
        x = self.features(x)
        x = self.cbam(x)
        x = self.avgpool(x)
        x = torch.flatten(x, 1)
        x = self.classifier(x)
        return x

def load_efficientnet_oral():
    with open(MODEL_DIR + "class_labels_oral.json") as f:
        labels = json.load(f)
    num_classes = len(labels)
    model = EfficientNetCBAM(num_classes)
    model.load_state_dict(torch.load(
        MODEL_DIR + "efficientnet_oral.pth", map_location="cpu"))
    model.eval()
    return model, labels

# ── U-Net Segmentation ────────────────────────────────────────
# Architecture matches the trained checkpoint: 4-level encoder/decoder
# (64/128/256/512 channels, 1024-channel bottleneck)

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
        # Encoder (4 down-levels + bottleneck)
        self.c1 = DoubleConv(3, 64)
        self.c2 = DoubleConv(64, 128)
        self.c3 = DoubleConv(128, 256)
        self.c4 = DoubleConv(256, 512)
        self.bottleneck = DoubleConv(512, 1024)
        self.pool = nn.MaxPool2d(2)

        # Decoder (numbered to match skip-connection level, deepest = 4)
        self.up4 = nn.ConvTranspose2d(1024, 512, 2, stride=2)
        self.dc4 = DoubleConv(1024, 512)
        self.up3 = nn.ConvTranspose2d(512, 256, 2, stride=2)
        self.dc3 = DoubleConv(512, 256)
        self.up2 = nn.ConvTranspose2d(256, 128, 2, stride=2)
        self.dc2 = DoubleConv(256, 128)
        self.up1 = nn.ConvTranspose2d(128, 64, 2, stride=2)
        self.dc1 = DoubleConv(128, 64)

        self.out = nn.Conv2d(64, 1, 1)

    def forward(self, x):
        c1 = self.c1(x)
        c2 = self.c2(self.pool(c1))
        c3 = self.c3(self.pool(c2))
        c4 = self.c4(self.pool(c3))
        b  = self.bottleneck(self.pool(c4))

        u4 = self.dc4(torch.cat([self.up4(b),  c4], 1))
        u3 = self.dc3(torch.cat([self.up3(u4), c3], 1))
        u2 = self.dc2(torch.cat([self.up2(u3), c2], 1))
        u1 = self.dc1(torch.cat([self.up1(u2), c1], 1))
        return torch.sigmoid(self.out(u1))

def load_unet_oral():
    model = UNet()
    model.load_state_dict(torch.load(
        MODEL_DIR + "unet_oral.pth", map_location="cpu"))
    model.eval()
    return model