FROM ruby:3.4-slim
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends gosu build-essential libsqlite3-dev libpq-dev python3 python3-xlrd poppler-utils tesseract-ocr tesseract-ocr-eng tesseract-ocr-spa && rm -rf /var/lib/apt/lists/*
COPY Gemfile Gemfile.lock ./
RUN bundle config set without test && bundle install
COPY . .
ENTRYPOINT ["/app/bin/demo-entrypoint"]
ENV BIND=0.0.0.0 PORT=8080
CMD ["bundle", "exec", "ruby", "bin/demo.rb"]
