- Demo page: https://demo.flisk.si/d/backpack-app-003d7a
- Built by GitHub Actions: https://github.com/flisk-sh/flisk-demo-worker/actions/runs/46815538887

# Flisk demo for @backpack

web · api · api-migrator

```bash
npm install -g @flisk-sh/flisk
flisk doctor
flisk up
```

Live links, while a live run is up (click them on the demo page):
https://demo.flisk.si/d/backpack-app-003d7a

On your own machine, after `flisk up`:

- dashboard-app: `http://app.flisk-saas-starter.localhost/dashboard-app`
- checkout-app: `http://app.flisk-saas-starter.localhost/checkout-app`
- dashboard-api: `http://api.flisk-saas-starter.localhost/api/dashboard/health`
- billing-api: `http://api.flisk-saas-starter.localhost/api/billing/health`

Edit any service under `services/` and it reloads. `flisk status` shows what is running.
