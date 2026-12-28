# Example product for `tests/stack.sh product`
FROM python:3.13-alpine@sha256:2dafa4c95926379dcc636436837cce19e084c7c42cf65f141e011529febca06e
RUN pip install --no-cache-dir --disable-pip-version-check pg8000==1.31.8 \
    && install -d -o 1000 -g 1000 /uploads
COPY app.py /app.py
USER 1000:1000
CMD ["python", "-u", "/app.py", "api"]
