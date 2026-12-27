# CachePilot - Frontend Development Guide

Author: Patrick Schlesinger <cachepilot@msrv-digital.de>  
Company: MSRV Digital  
Version: 2.1.2-Beta  
License: MIT

Copyright (c) 2025 Patrick Schlesinger, MSRV Digital

---

**BETA SOFTWARE NOTICE**

The CachePilot frontend is part of v2.1.2-Beta and is under active development. All core features are functional and tested. UI/UX improvements and additional dashboard features are ongoing. Test thoroughly before production deployment.

---

This guide covers the React-based frontend for CachePilot.

## Overview

The CachePilot frontend is a modern React application built with:
- **React 18** - UI framework
- **TypeScript** - Type-safe development
- **Vite** - Fast build tool
- **Tailwind CSS** - Utility-first CSS framework
- **React Query** - Data fetching and caching
- **Axios** - HTTP client

## Prerequisites

- Node.js 20.19+ or 22.12+ (Vite 7 does not support older versions)
- Running CachePilot API
- API key for authentication

## Quick Start

```bash
# Navigate to frontend directory
cd /opt/cachepilot/frontend

# Install dependencies
npm install

# Start development server
npm run dev

# Build for production
npm run build
```

## Project Structure

```
frontend/
├── package.json          # Dependencies and scripts
├── tsconfig.json         # TypeScript configuration
├── vite.config.ts        # Vite build configuration
├── tailwind.config.js    # Tailwind CSS configuration
├── .env.example          # Environment variables template
├── public/favicon.svg
└── src/
    ├── main.tsx          # Entry point, React Query and feedback provider
    ├── App.tsx           # Login, session handling, routes
    ├── index.css         # Shared classes: btn, input, card, table
    ├── api/              # API client and types
    ├── hooks/            # React Query hooks
    ├── utils/format.ts   # Formatting, ports and status colors
    └── components/
        ├── ui.tsx            # Messages, confirmation dialog, badges, copy fields
        ├── Layout.tsx
        ├── Dashboard.tsx
        ├── TenantList.tsx
        ├── TenantTable.tsx   # Shared by dashboard and list
        ├── AlertList.tsx     # Open alerts, repeats grouped
        ├── Health.tsx
        ├── CreateTenant.tsx
        ├── MemoryFields.tsx  # Shared by create form and settings
        ├── TenantDetail.tsx  # Header, actions and tabs
        └── tenant/           # One file per tab
```

Use `useFeedback()` from `ui.tsx` for messages (`notify`) and for every action
that destroys data or interrupts clients (`confirm`). Do not use `window.confirm`.

## Development

### Environment Configuration

No `.env` file is needed. `VITE_API_BASE_URL` is the only variable the code reads.
It defaults to `/api`, and must include `/api` if you set it. The API key is entered
on the login page and never belongs in a build.

### Available Scripts

```bash
# Development server (hot reload)
npm run dev

# Build for production
npm run build

# Preview production build
npm run preview

# Type checking
npx tsc --noEmit
```

### Development Server

The development server runs at `http://localhost:3000` and forwards `/api` to
`http://localhost:8000`. On a server with live tenants it therefore acts on live tenants.

### API Integration

`src/api/client.ts` adds the API key, turns API errors into readable messages and
ends the session on a 401. Components call it through the hooks in `src/hooks/`.

## Production Build

### Building

```bash
# Build optimized production bundle.
# nginx serves dist/ directly, so on a server this goes live at once.
npm run build

# Output in dist/ directory
ls -la dist/
```

### Build Output

```
dist/
├── index.html           # Entry HTML file
├── assets/             # Bundled assets
│   ├── index-[hash].js   # JavaScript bundle
│   └── index-[hash].css  # CSS bundle
└── favicon.svg         # Application icon
```

### Deployment with Nginx

#### Nginx Configuration

Create `/etc/nginx/sites-available/cachepilot-frontend`:

```nginx
server {
    listen 80;
    server_name redis-manager.example.com;
    
    root /opt/cachepilot/frontend/dist;
    index index.html;
    
    # Frontend
    location / {
        try_files $uri $uri/ /index.html;
    }
    
    # API Proxy
    location /api/ {
        proxy_pass http://localhost:8000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_cache_bypass $http_upgrade;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
    
    # Enable gzip compression
    gzip on;
    gzip_vary on;
    gzip_types text/plain text/css application/json application/javascript text/xml application/xml application/xml+rss text/javascript;
    
    # Cache static assets
    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2|ttf|eot)$ {
        expires 1y;
        add_header Cache-Control "public, immutable";
    }
}
```

#### Enable Site

```bash
# Create symlink
sudo ln -s /etc/nginx/sites-available/cachepilot-frontend /etc/nginx/sites-enabled/

# Test configuration
sudo nginx -t

# Reload nginx
sudo systemctl reload nginx
```

### SSL/TLS with Let's Encrypt

```bash
# Install certbot
sudo apt install certbot python3-certbot-nginx

# Obtain certificate
sudo certbot --nginx -d redis-manager.example.com

# Auto-renewal is configured automatically
```

## Testing

- `tests/e2e/test_ui.py` drives every page in a real browser inside a sandbox with its own Docker daemon. Run it with `tests/e2e/run.sh`.
- `tests/e2e/live_smoke.py` only reads, so it is safe on production.

## Troubleshooting

### Common Issues

**Issue: "Cannot connect to API"**
- Check API is running: `systemctl status cachepilot-api`
- Check CORS settings in `/etc/cachepilot/api.yaml`
- Test API directly: `curl http://localhost:8000/api/v1/health`
- Check nginx is running: `systemctl status nginx`
- Check nginx config: `nginx -t`

**Issue: "Invalid API key"**
- Check that the key is listed: `cachepilot api key list`
- Check API key format (should be 64 character hex string)
- Generate new key if needed: `cachepilot api key generate <name>`

**Issue: "Build fails"**
- Clear node_modules: `rm -rf node_modules && npm install`
- Check Node.js version: `node --version` (20.19+ or 22.12+)
- Review build errors in terminal output
- Check TypeScript errors: `npx tsc --noEmit`

**Issue: "White screen after deployment"**
- Check browser console for errors
- Verify nginx configuration
- Check file permissions in `dist/` directory
- Ensure API proxy is working

## Resources

- [React Documentation](https://react.dev/)
- [TypeScript Handbook](https://www.typescriptlang.org/docs/)
- [Vite Guide](https://vitejs.dev/guide/)
- [Tailwind CSS Docs](https://tailwindcss.com/docs)
- [React Query Docs](https://tanstack.com/query/latest)

## See Also

- [API Documentation](API.md) - REST API reference
- [Configuration Guide](CONFIGURATION.md) - Configuration reference
- [Deployment Guide](DEPLOYMENT.md) - Deployment instructions
