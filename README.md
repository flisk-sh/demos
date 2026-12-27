- Demo page: https://demo.flisk.si/d/ada-store-353041
- Built by GitHub Actions: https://github.com/flisk-sh/flisk-demo-worker/actions/runs/52143423409

# Flisk demo for @ada

web · api · api-migrator

```bash
npm install -g @flisk-sh/flisk
flisk doctor
flisk up
```

Live links, while a live run is up (click them on the demo page):
https://demo.flisk.si/d/ada-store-353041

On your own machine, after `flisk up`:

- storefront-web: `http://app.flisk-ecommerce-example.localhost/storefront-web`
- catalog-api: `http://api.flisk-ecommerce-example.localhost/api/catalog/health`

Edit any service under `services/` and it reloads. `flisk status` shows what is running.
