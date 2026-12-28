# Registry Documentation

This directory contains documentation about the Registry system. This includes architectural decisions, personas, mission statements, and other important documents that help explain the system.

## Important Note

The contents of this directory are informational and possibly aspirational. They may not reflect the current implementation of the system at any given time. These documents serve as:

- Design intentions and goals
- Architectural decisions and patterns
- User personas and scenarios
- System capabilities and constraints
- Future development plans

While we strive to keep documentation up-to-date, the source code is the ultimate source of truth for current system behavior.

## Directory Structure

- `/architecture` - System architecture documents and design decisions, such as the [PriceOps model](architecture/priceops-model.md)
- `/deployment` - Instructions and configurations for deploying Registry
- `/guides` - Task guides, such as [publishing offers](guides/publishing-offers.md) as a tenant admin, or [editing your pages](guides/editing-pages.md)
- `/operations` - Operator runbooks, such as [bootstrapping the platform tenant](operations/platform-tenant-bootstrap.md)
- `/personas` - User personas and scenarios that drive development
- `MISSION.md` - Core mission and vision statements
- `TECHNICAL.md` - More comprehensive technical overview for developers and system administrators
- `ROADMAP.md` - Current development roadmap and project milestones

## Documentation Types

- **Personas**: Understand the users and stakeholders
- **Architecture**: Deep dive into system design
- **Technical Details**: Implementation specifics
- **Deployment**: Installation and configuration guidance
- **Roadmap**: Current development priorities and future plans

## Contributing

When adding new documentation:
1. Choose the appropriate subdirectory
2. Follow existing document formats
3. Include clear dates or version information
4. Update this README.md if adding new directories

## Questions or Concerns

If you find documentation that seems outdated or inaccurate, please:
1. Check the current implementation
2. Create an issue to discuss any discrepancies
3. Propose updates to align documentation with reality
