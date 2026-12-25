import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as s3 from 'aws-cdk-lib/aws-s3';

// Stateful data shared by every stage. Termination protection on, bucket retained.
export class ValheimDataStack extends cdk.Stack {
  public readonly bucket: s3.Bucket;

  constructor(scope: Construct, id: string, props?: cdk.StackProps) {
    super(scope, id, props);
    this.tags.setTag('Project', 'valheim');
    this.tags.setTag('Stage', 'data');

    this.bucket = new s3.Bucket(this, 'SavesBucket', {
      bucketName: `valheim-saves-${this.account}-${this.region}`,
      versioned: true,
      encryption: s3.BucketEncryption.S3_MANAGED,
      blockPublicAccess: s3.BlockPublicAccess.BLOCK_ALL,
      objectOwnership: s3.ObjectOwnership.BUCKET_OWNER_ENFORCED,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
      enforceSSL: true,
      lifecycleRules: [
        {
          id: 'KeepLast30Saves',
          prefix: 'valheim-saves/',
          noncurrentVersionExpiration: cdk.Duration.days(1),
          noncurrentVersionsToRetain: 29,
        },
        {
          id: 'KeepLast30GammaSaves',
          prefix: 'valheim-saves-gamma/',
          noncurrentVersionExpiration: cdk.Duration.days(1),
          noncurrentVersionsToRetain: 29,
        },
        {
          id: 'ExpireLogs',
          prefix: 'logs/',
          expiration: cdk.Duration.days(30),
          noncurrentVersionExpiration: cdk.Duration.days(1),
        },
        { id: 'LogsDeleteMarkers', prefix: 'logs/', expiredObjectDeleteMarker: true },
        { id: 'AbortIncompleteUploads', abortIncompleteMultipartUploadAfter: cdk.Duration.days(7) },
      ],
    });

    // Keep the SSE-C upload block the bucket has today (no L2 property for it).
    (this.bucket.node.defaultChild as s3.CfnBucket).addPropertyOverride(
      'BucketEncryption.ServerSideEncryptionConfiguration.0.BlockedEncryptionTypes.EncryptionType', ['SSE-C']);
  }
}
