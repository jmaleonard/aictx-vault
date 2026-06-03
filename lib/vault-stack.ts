import * as cdk from "aws-cdk-lib";
import { Construct } from "constructs";
import * as s3 from "aws-cdk-lib/aws-s3";
import * as kms from "aws-cdk-lib/aws-kms";
import * as iam from "aws-cdk-lib/aws-iam";

/**
 * A self-contained, security-hardened S3 + KMS + IAM stack that gives a single
 * engineer a private, encrypted vault for AI workspace context files, usable as
 * a `git-remote-s3` remote.
 *
 * Design goals:
 *  - Asset-free: synthesizes to a plain CloudFormation template that deploys with
 *    `aws cloudformation deploy` and NO `cdk bootstrap`.
 *  - Environment-agnostic: no hard-coded account/region; works in any account.
 *  - Secure by default: Block Public Access (4/4), SSE-KMS + Bucket Keys,
 *    versioning, TLS enforced, ACLs disabled, least-privilege IAM.
 */
export class VaultStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props?: cdk.StackProps) {
    super(scope, id, props);

    /** Parameters, overridable at deploy time. */
    const bucketNameParam = new cdk.CfnParameter(this, "BucketName", {
      type: "String",
      default: "",
      description:
        "Vault bucket name. Leave blank to auto-name aictx-ctx-<account>-<region>.",
    });

    const prefixParam = new cdk.CfnParameter(this, "Prefix", {
      type: "String",
      default: "ai-context",
      description: "Key prefix used as the git-remote-s3 repo path (s3://bucket/<prefix>).",
    });

    const expireNoncurrentDays = new cdk.CfnParameter(this, "ExpireNoncurrentDays", {
      type: "Number",
      default: 90,
      minValue: 1,
      description: "Days after which noncurrent (overwritten) object versions are deleted.",
    });

    /**
     * Use the caller-supplied name if given, else derive a stable default that
     * is unique per account+region. CfnParameter defaults cannot embed
     * pseudo-params, so the default is computed with a Condition + Fn::Sub.
     */
    const useDefaultName = new cdk.CfnCondition(this, "UseDefaultBucketName", {
      expression: cdk.Fn.conditionEquals(bucketNameParam.valueAsString, ""),
    });
    const bucketName = cdk.Fn.conditionIf(
      useDefaultName.logicalId,
      cdk.Fn.sub("aictx-ctx-${AWS::AccountId}-${AWS::Region}"),
      bucketNameParam.valueAsString,
    ).toString();

    /**
     * KMS key. The default key policy grants the account root admin, which lets
     * the least-privilege IAM policy below delegate kms:Decrypt/GenerateDataKey.
     */
    const key = new kms.Key(this, "VaultKey", {
      description: "aictx AI Context Vault encryption key",
      enableKeyRotation: true,
      alias: "alias/ai-context-vault",
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    /** S3 bucket, hardened: BPA 4/4, SSE-KMS, versioning, TLS-only, ACLs off. */
    const bucket = new s3.Bucket(this, "VaultBucket", {
      bucketName,
      blockPublicAccess: s3.BlockPublicAccess.BLOCK_ALL,
      encryption: s3.BucketEncryption.KMS,
      encryptionKey: key,
      /** Bucket Keys cut KMS request cost. */
      bucketKeyEnabled: true,
      versioned: true,
      /** Adds the aws:SecureTransport=false deny statement to the bucket policy. */
      enforceSSL: true,
      /** BucketOwnerEnforced disables ACLs entirely. */
      objectOwnership: s3.ObjectOwnership.BUCKET_OWNER_ENFORCED,
      /** Never auto-delete a vault. */
      removalPolicy: cdk.RemovalPolicy.RETAIN,
      lifecycleRules: [
        {
          id: "expire-noncurrent-and-abort-mpu",
          enabled: true,
          /** Placeholder overridden below to reference the CfnParameter. */
          noncurrentVersionExpiration: cdk.Duration.days(90),
          abortIncompleteMultipartUploadAfter: cdk.Duration.days(7),
        },
      ],
    });

    /** Wire the lifecycle noncurrent-expiry to the parameter via L1 override. */
    const cfnBucket = bucket.node.defaultChild as s3.CfnBucket;
    cfnBucket.addPropertyOverride(
      "LifecycleConfiguration.Rules.0.NoncurrentVersionExpiration.NoncurrentDays",
      expireNoncurrentDays.valueAsNumber,
    );

    /**
     * Deny PutObject that explicitly requests a non-KMS server-side encryption.
     * The Null guard allows header-less puts (git-remote-s3 sends none) to fall
     * through to the bucket's default SSE-KMS encryption, so every object is
     * still KMS-encrypted with the vault key, without breaking the transport.
     */
    bucket.addToResourcePolicy(
      new iam.PolicyStatement({
        sid: "DenyNonKmsEncryptionHeader",
        effect: iam.Effect.DENY,
        principals: [new iam.AnyPrincipal()],
        actions: ["s3:PutObject"],
        resources: [bucket.arnForObjects("*")],
        conditions: {
          StringNotEquals: { "s3:x-amz-server-side-encryption": "aws:kms" },
          Null: { "s3:x-amz-server-side-encryption": "false" },
        },
      }),
    );

    /**
     * Least-privilege managed policy the engineer attaches to their IAM user or
     * role. Exactly the permissions git-remote-s3 needs: list the bucket,
     * read/write/delete objects, and use the key.
     */
    const accessPolicy = new iam.ManagedPolicy(this, "VaultAccessPolicy", {
      managedPolicyName: "AiContextVaultAccess",
      description: "Least-privilege access for git-remote-s3 to the AI Context Vault.",
      statements: [
        new iam.PolicyStatement({
          sid: "ListVaultBucket",
          effect: iam.Effect.ALLOW,
          actions: ["s3:ListBucket", "s3:GetBucketLocation"],
          resources: [bucket.bucketArn],
        }),
        new iam.PolicyStatement({
          sid: "ReadWriteVaultObjects",
          effect: iam.Effect.ALLOW,
          actions: ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
          resources: [bucket.arnForObjects("*")],
        }),
        new iam.PolicyStatement({
          sid: "UseVaultKey",
          effect: iam.Effect.ALLOW,
          actions: ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"],
          resources: [key.keyArn],
        }),
      ],
    });

    /** Stack outputs surfaced to the operator after deploy. */
    new cdk.CfnOutput(this, "BucketNameOut", {
      value: bucket.bucketName,
      description: "Vault bucket name.",
    });
    new cdk.CfnOutput(this, "KmsKeyArn", {
      value: key.keyArn,
      description: "Vault KMS key ARN.",
    });
    new cdk.CfnOutput(this, "AccessPolicyArn", {
      value: accessPolicy.managedPolicyArn,
      description: "Attach this to your IAM user/role: aws iam attach-user-policy --policy-arn <this>.",
    });
    new cdk.CfnOutput(this, "RemoteUrl", {
      value: cdk.Fn.sub("s3://${profile}@${bucket}/${prefix}", {
        profile: "YOUR_AWS_PROFILE",
        bucket: bucket.bucketName,
        prefix: prefixParam.valueAsString,
      }),
      description: "git-remote-s3 URL (replace YOUR_AWS_PROFILE with your aws profile name).",
    });
    new cdk.CfnOutput(this, "GitRemoteAddHint", {
      value: cdk.Fn.sub("git remote add origin s3://${bucket}/${prefix}", {
        bucket: bucket.bucketName,
        prefix: prefixParam.valueAsString,
      }),
      description: "Copy-paste to wire your local repo to the vault.",
    });
  }
}
