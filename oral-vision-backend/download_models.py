import os
from huggingface_hub import hf_hub_download, login
from huggingface_hub.errors import EntryNotFoundError

HF_TOKEN = os.environ.get('HF_TOKEN')
REPO_ID = 'moizpirzada1/oral-vision-models'

files = [
    'best.pt', 'OralVision_xgboost.pkl', 'yolov8m-seg.pt',
    'your_improved_feature_extractor.pth', 'your_improved_pipeline.pkl',
    'your_improved_scaler.pkl', 'your_improved_xgboost.pkl',
    'gender_encoder.pkl', 'label_encoder.pkl',
    'unet_oral.pth', 'efficientnet_oral.pth', 'class_labels_oral.json'
]

FORCE_REFRESH = {'unet_oral.pth', 'efficientnet_oral.pth'}

os.makedirs('models', exist_ok=True)
os.makedirs('models/symptom', exist_ok=True)

if HF_TOKEN:
    login(token=HF_TOKEN)

for f in files:
    dest = f'models/{f}'
    if f in FORCE_REFRESH and os.path.exists(dest):
        print(f'Force-refreshing {f} (removing stale local copy)...')
        os.remove(dest)
    if not os.path.exists(dest):
        print(f'Downloading {f}...')
        try:
            hf_hub_download(repo_id=REPO_ID, filename=f, repo_type='model', local_dir='models')
            print(f'Done: {f}')
        except Exception as e:
            print(f'WARNING: could not download {f} ({e}). Skipping, app will handle missing file at load time.')
    else:
        print(f'Already exists: {f}')

print('Model download step complete (see warnings above for any skipped files).')
