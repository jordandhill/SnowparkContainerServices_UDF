FROM python:3.11-slim

# flask and gunicorn are required. Add your extra pip packages via the
# PIP_PACKAGES variable in config.env — no need to edit this file.
ARG PIP_PACKAGES=""
RUN pip install --no-cache-dir flask gunicorn ${PIP_PACKAGES}

COPY app.py /app/app.py
WORKDIR /app

EXPOSE 8080
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "4", "--timeout", "120", "app:app"]
