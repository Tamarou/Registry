# Registry Deployment Guide

Registry offers multiple deployment options to meet your organization's specific needs, from quick cloud deployment to enterprise self-hosting.

## Self-Hosting (Recommended)

Self-hosting Registry gives you complete control over your data, unlimited customization capabilities, and cost-effective scaling.

### Why Self-Host?

**Data Ownership & Privacy**
- Complete control over sensitive student and family data
- Deploy in your own secure environment
- Meet specific compliance requirements (FERPA, GDPR, etc.)
- No third-party data sharing or storage concerns

**Cost Effectiveness**
- No monthly subscription fees
- Pay only for your infrastructure costs
- Scale economically with your organization's growth
- Avoid vendor lock-in and pricing changes

**Unlimited Customization**
- Modify workflows to match your specific processes
- Integrate with existing systems and databases
- Custom reporting and analytics
- White-label the interface with your branding

### Self-Hosting Options

#### Option 1: Docker Deployment (Easiest)

```bash
# Clone the repository
git clone https://github.com/perigrin/Registry.git
cd Registry

# Start with Docker Compose
docker-compose up -d

# Registry available at http://localhost:3000
```

#### Option 2: Cloud Provider Deployment

Deploy on any cloud provider:
- **AWS**: Use ECS, EC2, or Elastic Beanstalk
- **Google Cloud**: Deploy to Cloud Run or GKE
- **Azure**: Use Container Instances or AKS
- **DigitalOcean**: App Platform or Droplets
- **Linode**: Kubernetes Engine or Compute Instances

#### Option 3: On-Premises Deployment

For maximum security and control:
- Deploy on your own servers
- Integrate with existing infrastructure
- Use your existing database systems
- Custom network and security configurations

### Self-Hosting Support

**Community Support (Free)**
- GitHub Issues and Discussions
- Community documentation and guides
- Community-contributed plugins and extensions

**Enterprise Support (Paid)**
- Professional deployment assistance
- Custom development and integrations
- Priority support and training
- SLA guarantees and dedicated support team

Contact: enterprise@registry.com

---

## Render.com Deployment (Quick Demo)

For quick demos and evaluations, deploy Registry to Render.com:

### Prerequisites

1. GitHub repository with Registry codebase
2. Render.com account
3. Stripe account for payment processing: required to take any priced payment.
   Without it only $0 registrations complete; every priced one is refused.

### Quick Deploy

[![Deploy to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/perigrin/Registry)

### Manual Deployment Steps

#### 1. Database Setup

The `render.yaml` blueprint automatically creates a PostgreSQL database named `registry-db`.

#### 2. Environment Variables

Set these environment variables in your Render dashboard:

**Required:**
- `DB_URL` - Automatically set from database
- `MOJO_SECRET` - Auto-generated for the web service; the worker reads the same value from it
- `MOJO_MODE` - Set to `production`. In every mode except `development` and
  `test` the session cookie (and the `as-tenant` cookie, should the app ever set
  one) is `Secure`, `HttpOnly` and `SameSite=Lax`. This keys on the mode, not the
  request scheme, so a production deploy must be served over HTTPS, and a local
  run over plain HTTP must set `MOJO_MODE=development` or login will not stick

**Stripe:**
- `STRIPE_PUBLISHABLE_KEY` - Your Stripe publishable key
- `STRIPE_SECRET_KEY` - Your Stripe secret key. Required to take any priced
  payment, not optional for a demo: without it, or when the selling tenant's
  Stripe account is not ready, a priced cart is refused with a message to the
  user and nothing is enrolled. Only a $0 cart completes without Stripe.
- `STRIPE_WEBHOOK_SECRET` - Your Stripe webhook endpoint secret
- `STRIPE_CONNECT_WEBHOOK_SECRET` - The signing secret of the Connect webhook
  endpoint (`/webhooks/stripe/connect`), which receives events on sellers'
  own accounts. Required in production: without it every Connect delivery is
  refused and no such event settles

**Required in production (the platform's own Stripe account and first admin):**
- `PLATFORM_STRIPE_ACCOUNT_ID` - Tamarou's Stripe account id (`acct_...`)
- `PLATFORM_STRIPE_READY` - `true` once Stripe has approved that account, else `false`
- `PLATFORM_ADMIN_EMAIL` - the address of the platform tenant's first admin,
  who signs in by magic link to it

`docker-entrypoint.sh` runs `./registry platform bootstrap` after the schema
deploy, which writes the Stripe values onto the `registry` tenant and gives the
`registry` tenant's primary admin the configured email address (creating that
admin if the platform tenant has no admin-role member). With `MOJO_MODE=production`
a missing or malformed value stops the boot; elsewhere it is a warning. So does
a `PLATFORM_ADMIN_EMAIL` that already belongs to another user (a studio's, say):
bootstrap reports it as in use and writes nothing. If the `registry` tenant
already records a different Stripe account (one an admin set since), bootstrap
keeps it and its readiness as they are, and prints a warning naming both. The
admin email is still applied in that case: the warning does not stop it.
See [the platform tenant bootstrap runbook](docs/operations/platform-tenant-bootstrap.md)
for the pre-deploy checks, running the bootstrap by hand and verifying it.

**Email Configuration:**
- `NOTIFICATION_FROM_EMAIL` - The platform's From address, `noreply@tinyartempire.com` in `render.yaml`

The mail relay is any SMTP provider. Email::Sender reads these itself. Set them
in the dashboard on both `registry-app` and `registry-worker`:

- `EMAIL_SENDER_TRANSPORT` - `SMTP`
- `EMAIL_SENDER_TRANSPORT_HOST` - The provider's SMTP host
- `EMAIL_SENDER_TRANSPORT_PORT` - Its port, usually `587`
- `EMAIL_SENDER_TRANSPORT_SSL` - `starttls` for port 587, `ssl` for port 465
- `EMAIL_SENDER_TRANSPORT_SASL_USERNAME` - The SMTP username
- `EMAIL_SENDER_TRANSPORT_SASL_PASSWORD` - The SMTP password (secret)

At boot, production logs an error naming the transport, host, username or
password if it is missing.

#### 3. Services Deployed

The blueprint creates:

1. **Web Service** (`registry-app`)
   - Main application server
   - Handles HTTP requests
   - Auto-scaling enabled
   - Edge caching is a manual step, set once per service: Render dashboard ->
     `registry-app` -> Edge Caching, and turn it on for static file types. It
     is not set in `render.yaml` because the Blueprint spec could not be
     confirmed to support it. It lets Render's edge hold tenant logos
     (`/brand/logo/<sha>.<ext>`), which answer `Cache-Control: public,
     max-age=31536000, immutable` and set no cookie. A deploy purges the
     cache, and a changed logo has a new sha and so a new URL, so nothing
     else is needed to invalidate it.

2. **Worker Service** (`registry-worker`)  
   - Background job processing
   - Handles email notifications
   - Payment processing tasks

The recurring jobs (attendance check, waitlist expiration and the rest) are
queued by the web service at startup and run by the worker. There is no
scheduler service: `registry-scheduler` is deliberately not in `render.yaml`
and stays suspended in Render. Do not resume it; see the comment at the end of
`render.yaml`.

#### 4. Initial Setup

After deployment:

1. Visit your app URL to see the marketing page
2. Click "Start Your Tiny Art Empire" to begin tenant onboarding
3. Complete the registration steps
4. Access your tenant dashboard

### Demo Flow

#### Marketing Landing Page
- Visit: `https://your-app-name.onrender.com`
- Professional marketing page with features and pricing
- Clear call-to-action for signing up

#### Tenant Onboarding
1. **Welcome** - Introduction and process overview
2. **Profile** - Organization details and subdomain selection
3. **Team Setup** - Add admin user and team members
4. **Review** - Confirm the details and accept a platform offer (on day one, Solo: $0 plus 2.5% of each sale). There is no card or subscription step: accepting the offer creates the tenant.
5. **Completion** - Success page with next steps

#### Tenant Features
- Multi-child registration workflows
- Attendance tracking and reporting
- Payment processing and billing
- Parent-teacher communication
- Waitlist management
- Admin dashboards and analytics

### Health Monitoring

The application includes:
- Health check endpoint: `/health`
- Database connectivity verification
- Automatic service restart on failure

### Troubleshooting

#### Database Connection Issues
Check the `DB_URL` environment variable and database status in Render dashboard.

#### Application Won't Start
1. Check build logs for dependency installation errors
2. Verify all required environment variables are set
3. Check database migration status

#### Stripe Integration Issues  
1. Verify Stripe keys are correctly set. A priced checkout that says the
   organization "is not set up to take payments yet" (or "This payment cannot
   be taken right now") means `STRIPE_SECRET_KEY` is unset or empty, or the
   selling tenant's Stripe account is not ready; the log line starting
   `checkout refused:` or `one-time payment refused:` says which. Nothing was
   enrolled or charged.
2. Check webhook endpoint configuration
3. Review Stripe dashboard for failed payments
4. While `/terms` is the DRAFT placeholder (`Registry::Terms::VERSION` is
   `draft`), every checkout is refused in any `MOJO_MODE` but `development` and
   `test`, so `staging` refuses it too: nothing is written, no payment intent is
   created and the payer is told the terms are not final (ADR 005, ruling 12). This lifts when perigrin's own terms replace the
   placeholder in `templates/terms.html.ep` together with that version.

#### Terms of service
`/terms` is served anonymously on the apex and every tenant host from
`templates/terms.html.ep`. It states the platform's terms only; each studio's
booking terms are shown with its offers. It is a marked DRAFT placeholder until
perigrin supplies the text, and changing it needs his written OK.

### Stripe data retention

Stored Connect webhook payloads keep only the fields Registry reads of them, cut when the event is stored; there is no timed purge. A parent's name and email are kept in a payment's `stripe_customer_details` only until the Stripe customer is made, and are cleared then. The `held_refunds` job reads stored refund events from the last 3 days, and asks Stripe about refunds held for more than 6 hours.

### Performance Considerations

#### Scaling
- Web service auto-scales based on CPU/memory usage
- Worker service handles background jobs independently
- Database connection pooling enabled

#### Optimization
- Static assets served via CDN
- Database queries optimized with indexes
- Background job processing for heavy operations

### Security Features

- Input validation and sanitization
- CSRF protection on all forms
- SQL injection prevention
- XSS protection
- Secure session management: the session cookie and the `as-tenant` cookie are
  `Secure`, `HttpOnly` and `SameSite=Lax` in every `MOJO_MODE` except
  `development` and `test`, keyed on the mode and not the request scheme.
  `Lax` keeps the session on the Stripe 3-D Secure return and on magic-link
  login, both top-level GET navigations
- Environment-based configuration

### Monitoring & Logs

Access logs through Render dashboard:
- Application logs: Web service logs
- Background jobs: Worker service logs
- Database operations: Database logs
- Performance metrics: Built-in monitoring

### Demo Data

The application includes:
- Sample workflows and templates
- Test program types and configurations
- Demo outcome definitions
- Example pricing plans

### Support

For deployment issues:
- Check Render service logs
- Review environment variable configuration
- Verify database connectivity
- Contact support with specific error messages

### Next Steps

After successful deployment:
1. Configure custom domain (optional)
2. Set up monitoring and alerts
3. Configure backup strategies
4. Plan for production scaling
5. Implement additional security measures

---

**Note**: This deployment configuration is optimized for demo purposes. For production use, consider additional security hardening, backup strategies, and scaling configurations.