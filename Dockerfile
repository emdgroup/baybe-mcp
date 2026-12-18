FROM python:3.11-slim

RUN pip install --no-cache-dir uv

WORKDIR /app

COPY pyproject.toml uv.lock ./
COPY baybe_mcp ./baybe_mcp

RUN uv sync --frozen --no-dev

# Bake the version-guarded resource cache at build time so containers start
# fast and never need outbound network access to GitHub at runtime. The
# cache is keyed to the pinned baybe version in uv.lock, so rebuilding this
# image is the cache-invalidation mechanism (see docs/architecture/aws-scaling-proposal.md).
RUN uv run python -m baybe_mcp.server build --cache-dir /app/.baybe_mcp_cache

ENV PATH="/app/.venv/bin:$PATH"
EXPOSE 8000

# App files stay root-owned and read-only to the runtime user; the server
# tolerates a read-only cache (writes on cache miss are best-effort).
RUN useradd --system --no-create-home --uid 10001 app
USER 10001

ENTRYPOINT ["python", "-m", "baybe_mcp.server", "run", \
  "--transport", "streamable-http", \
  "--host", "0.0.0.0", \
  "--use-cache", "--cache-dir", "/app/.baybe_mcp_cache"]
