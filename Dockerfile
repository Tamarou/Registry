# Build stage - install dependencies and build tools
FROM perl:5.42.0 AS builder

# Install system dependencies
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    postgresql-client \
    libpq-dev \
    libcmark-dev \
    libxml2-dev \
    build-essential \
    git \
    curl \
    libargon2-dev \
    pkg-config \
  && rm -rf /var/lib/apt/lists/*

# Set working directory
WORKDIR /app

# Install exactly the versions cpanfile.snapshot pins (the same
# `carton install --deployment` CI runs), into /app/local. The snapshot also
# pins the test dependencies; they come along, since --deployment installs
# the whole cpanfile.
COPY cpanfile cpanfile.snapshot ./
RUN cpanm --notest Carton \
  && PERL_CPANM_OPT=--notest carton install --deployment

# Production stage - minimal runtime image
FROM perl:5.42.0

# Install only runtime dependencies (no build tools)
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    postgresql-client \
    libpq-dev \
    libcmark-dev \
    curl \
    libargon2-1 \
    libxml2 \
  && rm -rf /var/lib/apt/lists/*

# Set working directory
WORKDIR /app

# Copy application code
COPY . .

# Copy the snapshot-pinned modules (and sqitch, in local/bin) from the builder.
# After `COPY . .` so a developer's own ./local cannot replace them.
COPY --from=builder /app/local /app/local

# Copy and set up entrypoint script
COPY docker-entrypoint.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

# Make registry script executable
RUN chmod +x registry

# Set environment variables
ENV MOJO_MODE=production
ENV PERL5LIB=/app/local/lib/perl5:/app/lib
ENV PATH=/app/local/bin:$PATH
ENV PORT=10000

# Create storage directory and set permissions
RUN mkdir -p /app/storage \
  && chmod 755 /app/storage

# Create non-root user
RUN useradd -m -u 1001 registry \
  && chown -R registry:registry /app
USER registry

# Expose port
EXPOSE 10000

# Health check handled by Render platform

# Use entrypoint script to determine service type
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
