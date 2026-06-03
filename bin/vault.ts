#!/usr/bin/env node
import * as cdk from "aws-cdk-lib";
import { VaultStack } from "../lib/vault-stack";

const app = new cdk.App();

/**
 * Synthesize an environment-agnostic template so the committed
 * cloudformation/vault.template.json deploys into ANY account/region via
 * `aws cloudformation deploy` without `cdk bootstrap`.
 */
new VaultStack(app, "ai-context-vault", {
  description:
    "aictx AI Context Vault — secure private S3 bucket + KMS + least-privilege IAM for storing AI workspace context files with git-remote-s3 + git-crypt.",
});

app.synth();
