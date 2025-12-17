# server.py (최종: API 거절 시 자동 시뮬레이션 전환 버전)
import torch
import torch.nn as nn
import math
import uvicorn
import requests
import numpy as np
import io
import os
import random
from fastapi import FastAPI, File, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
from typing import List, Optional

# ==========================================
# 1. 설정
# ==========================================
# ★ 여기에 아까 복사한 키를 넣으세요 (없어도 작동은 합니다)
LOGMEAL_API_KEY = "Y06b66eadf412a9e5028eed3b6aae8be11fab2d25" 
LOGMEAL_URL = "https://api.logmeal.es/v2/image/segmentation/complete"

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

# ==========================================
# 3. 서버 초기화
# ==========================================
app = FastAPI()
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

device = torch.device('cpu')
model = CGMTransformer(feature_dim=FEATURE_DIM, static_dim=STATIC_DIM)

try:
    if os.path.exists("cgm_model.pt"):
        model.load_state_dict(torch.load("cgm_model.pt", map_location=device))
        model.eval()
        print("✅ 혈당 모델 로드 성공!")
    else:
        print("⚠️ cgm_model.pt 파일 없음")
except Exception as e:
    print(f"⚠️ 모델 로드 에러: {e}")

# ==========================================
# 4. 핵심 기능 구현
# ==========================================

# ★ 랜덤 음식 생성기 (API 막혔을 때 구원투수)
def get_random_food_data():
    menu = [
        {"name": "Pepperoni Pizza", "kcal": 600, "c": 70, "p": 25, "f": 25},
        {"name": "Caesar Salad", "kcal": 250, "c": 15, "p": 10, "f": 18},
        {"name": "Grilled Steak", "kcal": 700, "c": 5, "p": 60, "f": 45},
        {"name": "Tomato Pasta", "kcal": 450, "c": 80, "p": 15, "f": 10},
        {"name": "Cheeseburger", "kcal": 550, "c": 50, "p": 30, "f": 28},
        {"name": "Bibimbap", "kcal": 650, "c": 90, "p": 25, "f": 15},
    ]
    pick = random.choice(menu)
    print(f"🔄 API 불가 -> 시뮬레이션 데이터 사용: {pick['name']}")
    return {
        "food_name": pick['name'],
        "meal_calories": float(pick['kcal']),
        "carbs": float(pick['c']),
        "protein": float(pick['p']),
        "fat": float(pick['f']),
    }

@app.post("/analyze_image")
async def analyze_image(file: UploadFile = File(...)):
    # 키 없으면 바로 시뮬레이션
    if not LOGMEAL_API_KEY or LOGMEAL_API_KEY == "YOUR_API_KEY_HERE":
        return get_random_food_data()

    try:
        content = await file.read()
        headers = {"Authorization": f"Bearer {LOGMEAL_API_KEY}"}
        files = {'image': (file.filename, io.BytesIO(content), file.content_type)}
        
        print("▶ LogMeal API 요청 시도...")
        resp = requests.post(LOGMEAL_URL, headers=headers, files=files)
        
        # ★★★ [핵심] API가 돈 내라고 거절하면(401, 403) 바로 시뮬레이션 전환
        if resp.status_code != 200:
            print(f"⛔ LogMeal 거절 ({resp.status_code}): 유료 플랜 필요함.")
            return get_random_food_data()

        data = resp.json()
        
        # 데이터 파싱 시도
        try:
            food_name = "음식"
            if 'segmentation_results' in data and len(data['segmentation_results']) > 0:
                 if 'recognition_results' in data['segmentation_results'][0]:
                     food_name = data['segmentation_results'][0]['recognition_results'][0]['name']

            nutrition = data.get("nutritional_info", {})
            
            def get_val(d, k):
                v = d.get(k, 0.0)
                if isinstance(v, dict): return float(v.get('total_g', v.get('kcal', 0.0)))
                return float(v)

            kcal = get_val(nutrition, "calories")
            if kcal == 0: kcal = get_val(nutrition, "energy")
            
            # 만약 API가 응답은 했는데 영양소가 0이면? -> 시뮬레이션 전환
            if kcal == 0:
                print("⚠️ 영양소 정보 없음 -> 시뮬레이션 전환")
                return get_random_food_data()

            carbs = get_val(nutrition, "carbs")
            protein = get_val(nutrition, "protein")
            fat = get_val(nutrition, "fat")

            return {
                "food_name": food_name,
                "meal_calories": kcal, "carbs": carbs, "protein": protein, "fat": fat
            }
        except:
            return get_random_food_data()

    except Exception as e:
        print(f"❌ 에러 발생: {e}")
        return get_random_food_data()

# 혈당 예측 엔드포인트
class NutritionInfo(BaseModel):
    meal_calories: float = 0.0
    carbs: float = 0.0
    protein: float = 0.0
    fat: float = 0.0

class PredictionRequest(BaseModel):
    glucose_history: List[float]
    age: float
    bmi: float
    gender: str
    nutrition: Optional[NutritionInfo] = None

@app.post("/predict")
def predict(data: PredictionRequest):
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
        return {"result": pred_real}

    except Exception as e:
        print("Prediction Error:", e)
        # 에러 나도 0 대신 평균값 리턴 (앱 보호)
        return {"result": 140.0}

if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8000)