"""Image analysis and glucose inference with explicit failures and private inputs."""
import io
import json
import logging
import math
import os
import warnings
from typing import List, Literal, Optional
from urllib.parse import urlsplit

import requests
import torch
import torch.nn as nn
import uvicorn
from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field, confloat, conlist
from PIL import Image, UnidentifiedImageError
from starlette.concurrency import run_in_threadpool

logger = logging.getLogger(__name__)
LOGMEAL_API_KEY = os.environ.get("LOGMEAL_API_KEY", "").strip()
if not LOGMEAL_API_KEY:
    raise RuntimeError("LOGMEAL_API_KEY must be supplied through the environment")
LOGMEAL_URL = "https://api.logmeal.es/v2/image/segmentation/complete"
CORS_ORIGINS = json.loads(os.environ.get("CORS_ORIGINS", "[]"))
if not isinstance(CORS_ORIGINS, list):
    raise RuntimeError("CORS_ORIGINS must be a JSON list")
for origin in CORS_ORIGINS:
    if not isinstance(origin, str):
        raise RuntimeError("CORS origins must be strings")
    parsed = urlsplit(origin)
    if (parsed.scheme not in ("http", "https") or not parsed.netloc
            or parsed.username or parsed.password or parsed.path
            or parsed.query or parsed.fragment or "*" in origin):
        raise RuntimeError("CORS origins must be explicit scheme/host/port values")

MAX_IMAGE_BYTES = 5 * 1024 * 1024
MAX_REQUEST_BYTES = MAX_IMAGE_BYTES + 64 * 1024
MAX_RESPONSE_BYTES = 1024 * 1024
Image.MAX_IMAGE_PIXELS = 20_000_000

# 임시 스케일링 값 (혈당 0 안 나오게 방지)
FEAT_MEAN = [140.0, 80.0, 50.0, 1.5, 600.0, 70.0, 25.0, 20.0, 600.0, 70.0, 25.0, 20.0]
FEAT_STD  = [ 40.0, 15.0, 30.0, 0.5, 200.0, 30.0, 10.0, 10.0, 200.0, 30.0, 10.0, 10.0]

FEATURE_COLS = ["dexcom_gl", "hr", "activity_calories", "mets", "meal_calories", "carbs", "protein", "fat", "LM_Kcal", "LM_Carbs", "LM_Protein", "LM_Fat"]
FEATURE_DIM = len(FEATURE_COLS)
SEQ_LEN = 60
STATIC_DIM = 4 
GENDER_MAP = {"F": [1.0, 0.0], "M": [0.0, 1.0]} 

# ==========================================
# 2. 모델 구조 (그대로 유지)
# ==========================================
class PositionalEncoding(nn.Module):
    def __init__(self, d_model, max_len=2000):
        super().__init__()
        pe = torch.zeros(max_len, d_model, dtype=torch.float32)
        position = torch.arange(0, max_len, dtype=torch.float32).unsqueeze(1)
        div_term = torch.exp(torch.arange(0, d_model, 2, dtype=torch.float32) * (-math.log(10000.0) / d_model))
        pe[:, 0::2] = torch.sin(position * div_term)
        pe[:, 1::2] = torch.cos(position * div_term)
        self.register_buffer("pe", pe.unsqueeze(0))
    def forward(self, x):
        T = x.size(1)
        return x + self.pe[:, :T, :].to(x.dtype)

class CGMTransformer(nn.Module):
    def __init__(self, feature_dim, static_dim, hidden_dim=64, n_heads=4, n_layers=3, dropout=0.2):
        super().__init__()
        self.input_proj = nn.Linear(feature_dim, hidden_dim)
        self.pos = PositionalEncoding(hidden_dim)
        encoder_layer = nn.TransformerEncoderLayer(d_model=hidden_dim, nhead=n_heads, dim_feedforward=hidden_dim * 4, dropout=dropout, batch_first=True)
        self.encoder = nn.TransformerEncoder(encoder_layer, num_layers=n_layers)
        self.final_fc = nn.Sequential(
            nn.Linear(hidden_dim + static_dim, 64),
            nn.ReLU(),
            nn.Dropout(dropout),
            nn.Linear(64, 1),
        )
    def forward(self, seq, static_feat):
        x = self.input_proj(seq)
        x = self.pos(x)
        h = self.encoder(x)
        h_last = h[:, -1, :]
        out = torch.cat([h_last, static_feat], dim=1)
        return self.final_fc(out).squeeze(-1)


class BodySizeLimit:
    """Limit streamed requests before multipart parsing or JSON validation."""
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        original_send = send

        async def private_send(message):
            if message["type"] == "http.response.start":
                message["headers"] = list(message.get("headers", [])) + [
                    (b"cache-control", b"no-store"),
                    (b"x-content-type-options", b"nosniff"),
                ]
            await original_send(message)

        send = private_send
        chunks = []
        size = 0
        while True:
            message = await receive()
            if message["type"] == "http.disconnect":
                return
            chunk = message.get("body", b"")
            size += len(chunk)
            if size > MAX_REQUEST_BYTES:
                response = JSONResponse(status_code=413, content={"detail": "Request too large"})
                return await response(scope, receive, send)
            chunks.append(chunk)
            if not message.get("more_body", False):
                break
        delivered = False

        async def replay():
            nonlocal delivered
            if not delivered:
                delivered = True
                return {"type": "http.request", "body": b"".join(chunks), "more_body": False}
            return await receive()

        await self.app(scope, replay, send)


app = FastAPI()
app.add_middleware(BodySizeLimit)
app.add_middleware(
    CORSMiddleware,
    allow_origins=CORS_ORIGINS,
    allow_credentials=False,
    allow_methods=["POST"],
    allow_headers=["Content-Type", "Authorization"],
)


@app.exception_handler(RequestValidationError)
async def validation_error(request, exc):
    # Do not echo health data, uploaded contents or validation input to clients.
    return JSONResponse(status_code=422, content={"detail": "Invalid request"})


device = torch.device("cpu")
model = CGMTransformer(feature_dim=FEATURE_DIM, static_dim=STATIC_DIM)
model_ready = False
model_path = os.path.join(os.path.dirname(__file__), "cgm_model.pt")
try:
    if os.path.isfile(model_path):
        model.load_state_dict(torch.load(model_path, map_location=device, weights_only=True))
        model.eval()
        model_ready = True
    else:
        logger.warning("Prediction model unavailable")
except Exception:
    logger.error("Prediction model could not be loaded")


def clean_image(content: bytes) -> bytes:
    """Decode and re-encode pixels only; exclude filename, EXIF and other metadata."""
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(content)) as image:
                if image.format not in ("JPEG", "PNG"):
                    raise HTTPException(415, "Only JPEG and PNG images are supported")
                if getattr(image, "n_frames", 1) != 1:
                    raise HTTPException(422, "Animated images are not supported")
                image.load()
                pixels = image.convert("RGB")
                clean = Image.new("RGB", pixels.size)
                clean.paste(pixels)
                output = io.BytesIO()
                clean.save(output, format="JPEG", quality=90)
                result = output.getvalue()
                if len(result) > MAX_IMAGE_BYTES:
                    raise HTTPException(413, "Re-encoded image too large")
                return result
    except (UnidentifiedImageError, OSError, ValueError,
            Image.DecompressionBombWarning, Image.DecompressionBombError):
        raise HTTPException(422, "Invalid image") from None


def fetch_analysis(content: bytes):
    try:
        with requests.post(
            LOGMEAL_URL,
            headers={"Authorization": f"Bearer {LOGMEAL_API_KEY}"},
            files={"image": ("image.jpg", content, "image/jpeg")},
            timeout=(3.05, 15),
            allow_redirects=False,
            stream=True,
        ) as response:
            if response.status_code != 200:
                logger.warning("Image provider rejected request: status=%s", response.status_code)
                raise HTTPException(503, "Image analysis is temporarily unavailable")
            data_bytes = bytearray()
            for chunk in response.iter_content(chunk_size=16384):
                data_bytes.extend(chunk)
                if len(data_bytes) > MAX_RESPONSE_BYTES:
                    raise HTTPException(502, "Invalid image analysis response")
            data = json.loads(data_bytes)
    except requests.Timeout:
        raise HTTPException(504, "Image analysis timed out") from None
    except requests.RequestException:
        raise HTTPException(503, "Image analysis is temporarily unavailable") from None
    except (ValueError, UnicodeError):
        raise HTTPException(502, "Invalid image analysis response") from None

    try:
        name = data["segmentation_results"][0]["recognition_results"][0]["name"]
        if not isinstance(name, str) or not name.strip() or len(name) > 200:
            raise ValueError()
        nutrition = data["nutritional_info"]

        def nutrient(key):
            value = nutrition[key]
            if isinstance(value, dict):
                value = value["total_g"] if "total_g" in value else value["kcal"]
            if isinstance(value, bool):
                raise ValueError()
            value = float(value)
            if not math.isfinite(value) or not 0 <= value <= 100000:
                raise ValueError()
            return value

        return {
            "food_name": name,
            "meal_calories": nutrient("calories" if "calories" in nutrition else "energy"),
            "carbs": nutrient("carbs"),
            "protein": nutrient("protein"),
            "fat": nutrient("fat"),
        }
    except (KeyError, IndexError, TypeError, ValueError, OverflowError):
        # Missing nutrition must never be replaced with invented values.
        raise HTTPException(502, "Image analysis returned incomplete nutrition") from None


@app.post("/analyze_image")
async def analyze_image(file: UploadFile = File(...)):
    try:
        content = await file.read(MAX_IMAGE_BYTES + 1)
        if len(content) > MAX_IMAGE_BYTES:
            raise HTTPException(413, "Image too large")
        if not content:
            raise HTTPException(422, "Empty image")
        cleaned = await run_in_threadpool(clean_image, content)
        return await run_in_threadpool(fetch_analysis, cleaned)
    finally:
        await file.close()


NonNegative = confloat(ge=0, le=100000, allow_inf_nan=False)
Glucose = confloat(gt=0, le=1000, allow_inf_nan=False)


class NutritionInfo(BaseModel):
    meal_calories: NonNegative = 0.0
    carbs: NonNegative = 0.0
    protein: NonNegative = 0.0
    fat: NonNegative = 0.0


class PredictionRequest(BaseModel):
    glucose_history: conlist(Glucose, min_length=1, max_length=SEQ_LEN)
    age: float = Field(ge=0, le=130, allow_inf_nan=False)
    bmi: float = Field(gt=0, le=150, allow_inf_nan=False)
    gender: Literal["F", "M"]
    nutrition: Optional[NutritionInfo] = None


@app.post("/predict")
def predict(data: PredictionRequest):
    if not model_ready:
        raise HTTPException(503, "Prediction model unavailable")
    try:
        input_seq = []
        glucose_data = data.glucose_history[-SEQ_LEN:]
        while len(glucose_data) < SEQ_LEN:
            glucose_data.insert(0, FEAT_MEAN[0]) 

        nutr = data.nutrition
        kcal = nutr.meal_calories if nutr else 0.0
        carbs = nutr.carbs if nutr else 0.0
        prot = nutr.protein if nutr else 0.0
        fat = nutr.fat if nutr else 0.0

        for i, gl_val in enumerate(glucose_data):
            row = [0.0] * FEATURE_DIM
            row[0] = float(gl_val)
            
            if i == len(glucose_data) - 1:
                row[4] = kcal; row[5] = carbs; row[6] = prot; row[7] = fat
                row[8] = kcal; row[9] = carbs; row[10] = prot; row[11] = fat

            for j in range(FEATURE_DIM):
                if FEAT_STD[j] != 0: row[j] = (row[j] - FEAT_MEAN[j]) / FEAT_STD[j]
                else: row[j] = 0.0
            input_seq.append(row)
        
        seq_tensor = torch.tensor([input_seq], dtype=torch.float32)
        gender_vec = GENDER_MAP.get(data.gender, [1.0, 0.0]) 
        static_list = [data.age, data.bmi] + gender_vec
        static_tensor = torch.tensor([static_list], dtype=torch.float32)

        with torch.no_grad():
            output = model(seq_tensor, static_tensor)
            pred_scaled = output.item()
        
        pred_real = (pred_scaled * FEAT_STD[0]) + FEAT_MEAN[0]
        if not math.isfinite(pred_real):
            raise ValueError("Non-finite prediction")
        return {"result": pred_real}


    except Exception:
        logger.error("Prediction failed")
        raise HTTPException(503, "Prediction unavailable") from None


if __name__ == "__main__":
    uvicorn.run(app, host=os.environ.get("HOST", "127.0.0.1"), port=8000)
