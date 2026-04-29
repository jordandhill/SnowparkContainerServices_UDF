# Security

This repository contains sample / boilerplate code. It is not an officially
supported Snowflake product and is provided as-is.

## Reporting issues

If you discover a security issue in this sample code, please open a GitHub
issue describing the problem. Do not include credentials, account identifiers,
or other sensitive information in the issue.

## What this repo does NOT do

- It does not create, rotate, or store Snowflake credentials. Authentication
  is handled entirely by the Snowflake CLI (`~/.snowflake/connections.toml`).
- It does not open a public endpoint. The generated `spec.yaml` sets
  `public: false`, so the container is only reachable by the service function.
- It does not grant privileges. You are responsible for the role/grants model
  in your own account.
