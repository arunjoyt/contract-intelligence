FROM python:3.11-slim

WORKDIR /app

# HF_HOME is a fixed path so the reranker baked in at build time is found at run time.
ENV HF_HOME=/opt/hf \
    PIP_NO_CACHE_DIR=1 \
    PYTHONUNBUFFERED=1

# Install CPU-only torch before the requirements. The default Linux wheel pulls CUDA
# libraries (several GB) that the CPU reranker never uses; sentence-transformers keeps this one.
RUN pip install --index-url https://download.pytorch.org/whl/cpu torch==2.12.0

COPY requirements.txt .
RUN pip install -r requirements.txt

# Bake the reranker into the image, so a new container does not download it again.
# Keep the name in step with RERANKER_MODEL in retrieval/reranker.py.
RUN python -c "from sentence_transformers import CrossEncoder; \
CrossEncoder('cross-encoder/ms-marco-MiniLM-L-6-v2')"

COPY . .

EXPOSE 8000

# The frontend service uses this same image and overrides only this command.
CMD ["uvicorn", "api.main:app", "--host", "0.0.0.0", "--port", "8000"]
