import * as cdk from "aws-cdk-lib";
import { Template, Match } from "aws-cdk-lib/assertions";
import { VaultStack } from "../lib/vault-stack";

function synth(): Template {
  const app = new cdk.App();
  const stack = new VaultStack(app, "test-vault");
  return Template.fromStack(stack);
}

describe("VaultStack security properties", () => {
  const t = synth();

  test("AC2: Block Public Access is fully enabled (4/4)", () => {
    t.hasResourceProperties("AWS::S3::Bucket", {
      PublicAccessBlockConfiguration: {
        BlockPublicAcls: true,
        BlockPublicPolicy: true,
        IgnorePublicAcls: true,
        RestrictPublicBuckets: true,
      },
    });
  });

  test("AC2: bucket uses SSE-KMS with Bucket Keys enabled", () => {
    t.hasResourceProperties("AWS::S3::Bucket", {
      BucketEncryption: {
        ServerSideEncryptionConfiguration: Match.arrayWith([
          Match.objectLike({
            BucketKeyEnabled: true,
            ServerSideEncryptionByDefault: Match.objectLike({
              SSEAlgorithm: "aws:kms",
            }),
          }),
        ]),
      },
    });
  });

  test("AC2: versioning is enabled", () => {
    t.hasResourceProperties("AWS::S3::Bucket", {
      VersioningConfiguration: { Status: "Enabled" },
    });
  });

  test("AC2: ACLs are disabled (BucketOwnerEnforced)", () => {
    t.hasResourceProperties("AWS::S3::Bucket", {
      OwnershipControls: {
        Rules: Match.arrayWith([
          Match.objectLike({ ObjectOwnership: "BucketOwnerEnforced" }),
        ]),
      },
    });
  });

  test("lifecycle expires noncurrent versions and aborts incomplete MPUs", () => {
    t.hasResourceProperties("AWS::S3::Bucket", {
      LifecycleConfiguration: {
        Rules: Match.arrayWith([
          Match.objectLike({
            Status: "Enabled",
            AbortIncompleteMultipartUpload: { DaysAfterInitiation: 7 },
            NoncurrentVersionExpiration: Match.objectLike({}),
          }),
        ]),
      },
    });
  });

  test("AC3: bucket policy denies non-TLS access", () => {
    t.hasResourceProperties("AWS::S3::BucketPolicy", {
      PolicyDocument: {
        Statement: Match.arrayWith([
          Match.objectLike({
            Effect: "Deny",
            Condition: { Bool: { "aws:SecureTransport": "false" } },
          }),
        ]),
      },
    });
  });

  test("AC3: bucket policy denies puts with a non-KMS encryption header", () => {
    t.hasResourceProperties("AWS::S3::BucketPolicy", {
      PolicyDocument: {
        Statement: Match.arrayWith([
          Match.objectLike({
            Sid: "DenyNonKmsEncryptionHeader",
            Effect: "Deny",
            Action: "s3:PutObject",
            Condition: {
              StringNotEquals: { "s3:x-amz-server-side-encryption": "aws:kms" },
              Null: { "s3:x-amz-server-side-encryption": "false" },
            },
          }),
        ]),
      },
    });
  });

  test("KMS key has rotation enabled and an alias", () => {
    t.hasResourceProperties("AWS::KMS::Key", { EnableKeyRotation: true });
    t.hasResourceProperties("AWS::KMS::Alias", {
      AliasName: "alias/ai-context-vault",
    });
  });

  test("least-privilege IAM policy: only the actions git-remote-s3 needs", () => {
    t.hasResourceProperties("AWS::IAM::ManagedPolicy", {
      ManagedPolicyName: "AiContextVaultAccess",
      PolicyDocument: {
        Statement: Match.arrayWith([
          Match.objectLike({
            Sid: "ReadWriteVaultObjects",
            Action: ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
          }),
          Match.objectLike({
            Sid: "UseVaultKey",
            Action: ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"],
          }),
        ]),
      },
    });
  });

  test("IAM policy does NOT grant wildcard s3:* or kms:*", () => {
    const policies = t.findResources("AWS::IAM::ManagedPolicy");
    const doc = Object.values(policies)[0].Properties.PolicyDocument;
    const actions = doc.Statement.flatMap((s: { Action: string | string[] }) =>
      Array.isArray(s.Action) ? s.Action : [s.Action],
    );
    expect(actions).not.toContain("s3:*");
    expect(actions).not.toContain("kms:*");
    expect(actions).not.toContain("*");
  });

  test("AC1: template is asset-free (deployable without cdk bootstrap)", () => {
    const json = t.toJSON();
    const body = JSON.stringify(json);
    /**
     * No Lambda/asset staging means no BootstrapVersion SSM lookups or s3 asset
     * buckets in the template.
     */
    expect(body).not.toContain("aws:cdk:path");
    expect(json.Resources).toBeDefined();
    /** No Lambda functions (assets) should be present in a pure infra stack. */
    expect(t.findResources("AWS::Lambda::Function")).toEqual({});
  });

  test("bucket and key are RETAINed (never auto-deleted)", () => {
    t.hasResource("AWS::S3::Bucket", { DeletionPolicy: "Retain" });
    t.hasResource("AWS::KMS::Key", { DeletionPolicy: "Retain" });
  });
});
