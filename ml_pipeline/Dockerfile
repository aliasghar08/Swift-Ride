FROM python:3.11-slim

WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=8080

RUN pip install --no-cache-dir --upgrade pip && \
    pip install --no-cache-dir \
      --index-url https://download.pytorch.org/whl/cpu \
      torch torchvision && \
    pip install --no-cache-dir \
      fastapi uvicorn pydantic pillow numpy onnxruntime opencv-python-headless

COPY illumination_normalizer.py /app/illumination_normalizer.py
COPY serve_cnic_detector.py /app/serve_cnic_detector.py
COPY dist /app/dist

EXPOSE 8080

CMD ["sh", "-c", "uvicorn serve_cnic_detector:app --host 0.0.0.0 --port ${PORT:-8080}"]
