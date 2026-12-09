FROM python:3.12-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends gcc g++ \
    && rm -rf /var/lib/apt/lists/*
# Wheels are pre-fetched by scripts/Build-Image.ps1 so the build never needs PyPI access.
COPY wheels/ /wheels/
COPY requirements.txt .
RUN pip install --no-cache-dir --no-index --find-links /wheels setuptools wheel \
    && pip install --no-cache-dir --no-index --find-links /wheels --no-build-isolation \
       --target /deps -r requirements.txt

FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PORT=8080 PYTHONPATH=/deps
WORKDIR /app
COPY --from=build /deps /deps
COPY --chown=10001:10001 server.py .
USER 10001:10001
EXPOSE 8080
CMD ["python", "server.py"]
