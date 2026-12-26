import * as fs from 'fs';
import * as path from 'path';
import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as iam from 'aws-cdk-lib/aws-iam';
import * as ec2 from 'aws-cdk-lib/aws-ec2';
import * as lambda from 'aws-cdk-lib/aws-lambda';
import * as logs from 'aws-cdk-lib/aws-logs';
import * as s3Assets from 'aws-cdk-lib/aws-s3-assets';

export interface ValheimConfig {
  stage: string;
  vpcId: string;
  amiId: string;
  instanceType: string;
  savesBucket: string;
  savesPrefix?: string;
  serverName: string;
  worldName: string;
  duckSubdomain?: string;
  graceMinutes?: number;
  idleMinutes?: number;
  useEip: boolean;
  useSpot: boolean;
  ssmPrefix: string;
  maxRuntimeMinutes?: number;
  stackTtlMinutes?: number;
}

export interface ValheimStackProps extends cdk.StackProps {
  configPath: string;
}

export class ValheimStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props: ValheimStackProps) {
    super(scope, id, props);

    if (!fs.existsSync(props.configPath)) {
      throw new Error(`Missing config file: ${props.configPath}`);
    }
    const config: ValheimConfig = JSON.parse(fs.readFileSync(props.configPath, 'utf8'));

    const isProd = config.stage === 'prod';
    const nameSuffix = isProd ? '' : `-${config.stage}`;
    const instanceNameTag = isProd ? 'valheim-server' : `valheim-server-${config.stage}`;
    const savesPath = config.savesPrefix ? `valheim-saves-${config.savesPrefix}` : 'valheim-saves';

    const account = this.account;
    const region = this.region;

    cdk.Tags.of(this).add('Project', 'valheim');
    cdk.Tags.of(this).add('Stage', config.stage);
    this.tags.setTag('Project', 'valheim');
    this.tags.setTag('Stage', config.stage);
    cdk.Tags.of(this).add('max-runtime', String(config.maxRuntimeMinutes ?? 720));
    if (config.stackTtlMinutes) {
      const expiresAt = new Date(Date.now() + config.stackTtlMinutes * 60000).toISOString().slice(0, 16) + 'Z';
      cdk.Tags.of(this).add('expires-at', expiresAt);
      this.tags.setTag('expires-at', expiresAt);
    }

    // 1. Security Group & Optional Elastic IP (L1)
    const sg = new ec2.CfnSecurityGroup(this, 'ValheimSecurityGroup', {
      groupName: `valheim-sg${nameSuffix}-cdk`,
      groupDescription: isProd ? 'Valheim dedicated server (CDK managed)' : `Valheim dedicated server (${config.stage}, CDK managed)`,
      vpcId: config.vpcId,
      securityGroupIngress: [
        {
          ipProtocol: 'udp',
          fromPort: 2456,
          toPort: 2457,
          cidrIp: '0.0.0.0/0',
          description: 'Valheim game and query ports',
        },
      ],
      securityGroupEgress: [
        {
          ipProtocol: '-1',
          cidrIp: '0.0.0.0/0',
        },
      ],
    });

    let eip: ec2.CfnEIP | undefined;
    if (config.useEip) {
      eip = new ec2.CfnEIP(this, 'ValheimEip', {
        domain: 'vpc',
        tags: [{ key: 'Name', value: `valheim-eip${nameSuffix}-cdk` }],
      });
    }

    // 2. EC2 Runtime Role (L2 IAM) + Instance Profile (L1)
    const ec2Role = new iam.Role(this, 'ValheimEc2Role', {
      roleName: `valheim-ec2-role${nameSuffix}-cdk`,
      assumedBy: new iam.ServicePrincipal('ec2.amazonaws.com'),
      managedPolicies: [
        iam.ManagedPolicy.fromAwsManagedPolicyName('AmazonSSMManagedInstanceCore'),
      ],
    });

    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimS3LogUpload',
        actions: ['s3:PutObject'],
        resources: [`arn:aws:s3:::${config.savesBucket}/logs/${config.stage}/*`],
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimS3SavesAccess',
        actions: ['s3:ListBucket'],
        resources: [`arn:aws:s3:::${config.savesBucket}`],
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimS3SavesObjects',
        actions: ['s3:GetObject', 's3:PutObject', 's3:DeleteObject'],
        resources: [`arn:aws:s3:::${config.savesBucket}/${savesPath}/*`],
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimSsmParameters',
        actions: ['ssm:GetParameter', 'ssm:GetParameters', 'ssm:GetParametersByPath'],
        resources: [`arn:aws:ssm:${region}:${account}:parameter${config.ssmPrefix}/*`],
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimSsmKmsDecrypt',
        actions: ['kms:Decrypt'],
        resources: [`arn:aws:kms:${region}:${account}:key/*`],
        conditions: {
          StringEquals: { 'kms:ViaService': `ssm.${region}.amazonaws.com` },
        },
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimSelfTerminate',
        actions: ['ec2:TerminateInstances'],
        resources: [`arn:aws:ec2:${region}:${account}:instance/*`],
        conditions: {
          StringEquals: { 'ec2:ResourceTag/Name': instanceNameTag },
        },
      })
    );
    if (config.useEip) {
      ec2Role.addToPolicy(
        new iam.PolicyStatement({
          sid: 'ValheimAssociateEip',
          actions: ['ec2:AssociateAddress'],
          resources: [
            `arn:aws:ec2:${region}:${account}:elastic-ip/${eip!.attrAllocationId}`,
            `arn:aws:ec2:${region}:${account}:instance/*`,
            `arn:aws:ec2:${region}:${account}:network-interface/*`,
          ],
        })
      );
    }

    const instanceProfile = new iam.CfnInstanceProfile(this, 'ValheimInstanceProfile', {
      instanceProfileName: `valheim-ec2-profile${nameSuffix}-cdk`,
      roles: [ec2Role.roleName],
    });

    // 3. EC2 Launch Template (L1)
    const userDataRaw = fs
      .readFileSync(path.join(__dirname, '..', 'scripts', 'userdata-baked.sh'), 'utf8')
      .replace(/__REGION__/g, region)
      .replace(/__STAGE__/g, config.stage)
      .replace(/__BUCKET__/g, config.savesBucket)
      .replace(/__SAVES_PATH__/g, savesPath)
      .replace(/__SSM_PREFIX__/g, config.ssmPrefix)
      .replace(/__SERVER_NAME__/g, config.serverName)
      .replace(/__WORLD_NAME__/g, config.worldName)
      .replace(/__DUCK_SUBDOMAIN__/g, config.duckSubdomain ?? '')
      .replace(/__EIP_ALLOC_ID__/g, eip ? eip.attrAllocationId : '')
      .replace(/__GRACE_MINUTES__/g, String(config.graceMinutes ?? 5))
      .replace(/__IDLE_MINUTES__/g, String(config.idleMinutes ?? 5))
      .replace(/__MAX_RUNTIME_MIN__/g, String(config.maxRuntimeMinutes ?? 720));

    const launchTemplate = new ec2.CfnLaunchTemplate(this, 'ValheimLaunchTemplate', {
      launchTemplateName: `valheim-lt${nameSuffix}-cdk`,
      launchTemplateData: {
        imageId: config.amiId,
        instanceType: config.instanceType,
        securityGroupIds: [sg.attrGroupId],
        iamInstanceProfile: { arn: instanceProfile.attrArn },
        userData: cdk.Fn.base64(userDataRaw),
        instanceInitiatedShutdownBehavior: 'terminate',
        metadataOptions: { httpTokens: 'required', httpEndpoint: 'enabled' },
        blockDeviceMappings: [
          {
            deviceName: '/dev/sda1',
            ebs: { encrypted: true, volumeType: 'gp3', volumeSize: 20, deleteOnTermination: true },
          },
        ],
        ...(config.useSpot ? { instanceMarketOptions: { marketType: 'spot' } } : {}),
        tagSpecifications: [
          {
            resourceType: 'instance',
            tags: [
              { key: 'Name', value: instanceNameTag },
              { key: 'Project', value: 'valheim' },
              { key: 'Stage', value: config.stage },
              { key: 'max-runtime', value: String(config.maxRuntimeMinutes ?? 720) },
            ],
          },
        ],
      },
    });

    // 4. Lambda Execution Role (L2 IAM)
    const lambdaRole = new iam.Role(this, 'ValheimLambdaRole', {
      roleName: `valheim-lambda-role${nameSuffix}-cdk`,
      assumedBy: new iam.ServicePrincipal('lambda.amazonaws.com'),
      managedPolicies: [
        iam.ManagedPolicy.fromAwsManagedPolicyName('service-role/AWSLambdaBasicExecutionRole'),
      ],
    });

    lambdaRole.addToPolicy(new iam.PolicyStatement({
      sid: 'ValheimLambdaDescribe',
      actions: ['ec2:DescribeInstances'],
      resources: ['*'],
    }));
    lambdaRole.addToPolicy(new iam.PolicyStatement({
      sid: 'ValheimLambdaRunFromTemplate',
      actions: ['ec2:RunInstances'],
      resources: ['*'],
      conditions: { ArnLike: { 'ec2:LaunchTemplate': `arn:aws:ec2:${region}:${account}:launch-template/${launchTemplate.ref}` } },
    }));
    lambdaRole.addToPolicy(new iam.PolicyStatement({
      sid: 'ValheimLambdaTagOnLaunch',
      actions: ['ec2:CreateTags'],
      resources: [`arn:aws:ec2:${region}:${account}:instance/*`],
      conditions: { StringEquals: { 'ec2:CreateAction': 'RunInstances' } },
    }));
    lambdaRole.addToPolicy(new iam.PolicyStatement({
      sid: 'ValheimLambdaEbsEncryption',
      actions: ['kms:CreateGrant', 'kms:Decrypt', 'kms:DescribeKey', 'kms:GenerateDataKeyWithoutPlaintext', 'kms:ReEncrypt*'],
      resources: [`arn:aws:kms:${region}:${account}:key/*`],
      conditions: { StringEquals: { 'kms:ViaService': `ec2.${region}.amazonaws.com` } },
    }));
    lambdaRole.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimLambdaTerminateTagged',
        actions: ['ec2:TerminateInstances'],
        resources: [`arn:aws:ec2:${region}:${account}:instance/*`],
        conditions: {
          StringEquals: { 'ec2:ResourceTag/Name': instanceNameTag },
        },
      })
    );
    lambdaRole.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimLambdaPassEc2Role',
        actions: ['iam:PassRole'],
        resources: [ec2Role.roleArn],
        conditions: {
          StringEquals: { 'iam:PassedToService': 'ec2.amazonaws.com' },
        },
      })
    );
    lambdaRole.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimLambdaReadLaunchToken',
        actions: ['ssm:GetParameter'],
        resources: [`arn:aws:ssm:${region}:${account}:parameter${config.ssmPrefix}/launch_token`],
      })
    );
    lambdaRole.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimLambdaKmsDecrypt',
        actions: ['kms:Decrypt'],
        resources: [`arn:aws:kms:${region}:${account}:key/*`],
        conditions: {
          StringEquals: { 'kms:ViaService': `ssm.${region}.amazonaws.com` },
        },
      })
    );

    // 5. Lambda Log Group, Function, & Function URL (L1)
    const functionName = `valheim-launcher${nameSuffix}-cdk`;

    const logGroup = new logs.CfnLogGroup(this, 'ValheimLambdaLogGroup', {
      logGroupName: `/aws/lambda/${functionName}`,
      retentionInDays: isProd ? 14 : 3,
    });

    const lambdaAsset = new s3Assets.Asset(this, 'ValheimLambdaAsset', {
      path: path.join(__dirname, '..', 'lambda'),
    });

    const fn = new lambda.CfnFunction(this, 'ValheimLauncherFunction', {
      functionName,
      runtime: 'python3.12',
      handler: 'lambda_function.lambda_handler',
      timeout: 15,
      role: lambdaRole.roleArn,
      code: {
        s3Bucket: lambdaAsset.s3BucketName,
        s3Key: lambdaAsset.s3ObjectKey,
      },
      environment: {
        variables: {
          LAUNCH_TEMPLATE_NAME: launchTemplate.launchTemplateName!,
          INSTANCE_NAME_TAG: instanceNameTag,
          LAUNCH_TOKEN_PARAM: `${config.ssmPrefix}/launch_token`,
        },
      },
    });
    fn.addResourceDependency(logGroup);

    const fnUrl = new lambda.CfnUrl(this, 'ValheimLauncherUrl', {
      targetFunctionArn: fn.attrArn,
      authType: 'NONE',
    });

    new lambda.CfnPermission(this, 'ValheimLauncherUrlPermission', {
      functionName: fn.attrArn,
      action: 'lambda:InvokeFunctionUrl',
      principal: '*',
      functionUrlAuthType: 'NONE',
    });

    new lambda.CfnPermission(this, 'ValheimLauncherInvokePermission', {
      functionName: fn.attrArn,
      action: 'lambda:InvokeFunction',
      principal: '*',
      invokedViaFunctionUrl: true,
    });

    new cdk.CfnOutput(this, 'LauncherFunctionUrl', {
      value: fnUrl.attrFunctionUrl,
    });
    new cdk.CfnOutput(this, 'LaunchTemplateId', {
      value: launchTemplate.ref,
    });
    if (eip) {
      new cdk.CfnOutput(this, 'StaticIp', {
        value: eip.ref,
      });
    }
  }
}
