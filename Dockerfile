# syntax=docker/dockerfile:1

FROM rust:1.96-bookworm AS backend-build
WORKDIR /app
COPY backend/Cargo.toml backend/Cargo.lock ./
COPY backend/src ./src
COPY backend/migrations ./migrations
RUN cargo build --release

FROM debian:bookworm-slim AS whisper-build
ARG WHISPER_CPP_REF=master
ARG WHISPER_MODEL=base.en
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    cmake \
    curl \
    git \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone https://github.com/ggml-org/whisper.cpp.git whisper.cpp \
  && cd whisper.cpp \
  && git fetch --tags origin "${WHISPER_CPP_REF}" \
  && git checkout FETCH_HEAD \
  && cmake -B build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  && cmake --build build --config Release -j"$(nproc)" \
  && bash ./models/download-ggml-model.sh "${WHISPER_MODEL}"

FROM debian:bookworm-slim
ARG WHISPER_MODEL=base.en
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    ca-certificates \
    ffmpeg \
    libgomp1 \
  && rm -rf /var/lib/apt/lists/*

COPY --from=backend-build /app/target/release/local-dictation-backend /usr/local/bin/local-dictation-backend
COPY --from=whisper-build /src/whisper.cpp/build/bin/whisper-cli /opt/whisper.cpp/whisper-cli
COPY --from=whisper-build /src/whisper.cpp/models/ggml-${WHISPER_MODEL}.bin /opt/whisper.cpp/model.bin

ENV LOCAL_DICTATION_HOST=0.0.0.0
ENV LOCAL_DICTATION_PORT=8787
ENV LOCAL_DICTATION_FFMPEG_BINARY=ffmpeg
ENV LOCAL_DICTATION_WHISPER_BINARY=/opt/whisper.cpp/whisper-cli
ENV LOCAL_DICTATION_WHISPER_MODEL=/opt/whisper.cpp/model.bin
ENV LOCAL_DICTATION_REWRITE_ENABLED=false
ENV LOCAL_DICTATION_DATABASE_PATH=/data/history.sqlite3

VOLUME ["/data"]
EXPOSE 8787

ENTRYPOINT ["/usr/local/bin/local-dictation-backend"]
