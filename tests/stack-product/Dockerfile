# Example product for `tests/stack.sh product`
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7
RUN pip install --no-cache-dir --disable-pip-version-check pg8000==1.31.8 \
    && install -d -o 1000 -g 1000 /uploads
COPY app.py /app.py
USER 1000:1000
CMD ["python", "-u", "/app.py", "api"]
