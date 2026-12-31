FROM nginx:alpine
# Browsers ask for a newer version on every visit, so pages never mix with old styles or icons
RUN echo 'add_header Cache-Control "no-cache";' > /etc/nginx/conf.d/00-cache.conf && nginx -t
COPY . /usr/share/nginx/html
EXPOSE 80
