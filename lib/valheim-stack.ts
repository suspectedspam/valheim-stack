import * as fs from 'fs';
import * as path from 'path';
import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as iam from 'aws-cdk-lib/aws-iam';
import * as ec2 from 'aws-cdk-lib/aws-ec2';
import * as lambda from 'aws-cdk-lib/aws-lambda';
import * as logs from 'aws-cdk-lib/aws-logs';
import * as s3Assets from 'aws-cdk-lib/aws-s3-assets';

interface ValheimConfig {
  vpcId: string;
  amiId: string;
  instanceType: string;
  savesBucket: string;
  serverName: string;
  worldName: string;
  duckSubdomain?: string;
  graceMinutes?: number;
  idleMinutes?: number;
}

export class ValheimStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props?: cdk.StackProps) {
    super(scope, id, props);

    const configPath = path.join(__dirname, '..', 'config.local.json');
    if (!fs.existsSync(configPath)) {
      throw new Error('Missing config.local.json. Copy config.example.json to config.local.json and fill in your values.');
    }
    const config: ValheimConfig = JSON.parse(fs.readFileSync(configPath, 'utf8'));

    const account = this.account;
    const region = this.region;

    const launchTokenParam = new cdk.CfnParameter(this, 'LaunchToken', {
      type: 'String',
      noEcho: true,
      description: 'Shared secret token validated by valheim-launcher-cdk',
    });

    // 1. Security Group & Elastic IP (L1)
    const sg = new ec2.CfnSecurityGroup(this, 'ValheimSecurityGroup', {
      groupName: 'valheim-sg-cdk',
      groupDescription: 'Valheim dedicated server (CDK managed)',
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

    const eip = new ec2.CfnEIP(this, 'ValheimEip', {
      domain: 'vpc',
      tags: [{ key: 'Name', value: 'valheim-eip-cdk' }],
    });

    // 2. EC2 Runtime Role (L2 IAM) + Instance Profile (L1)
    const ec2Role = new iam.Role(this, 'ValheimEc2Role', {
      roleName: 'valheim-ec2-role-cdk',
      assumedBy: new iam.ServicePrincipal('ec2.amazonaws.com'),
      managedPolicies: [
        iam.ManagedPolicy.fromAwsManagedPolicyName('AmazonSSMManagedInstanceCore'),
      ],
    });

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
        resources: [`arn:aws:s3:::${config.savesBucket}/*`],
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimSsmParameters',
        actions: ['ssm:GetParameter', 'ssm:GetParameters', 'ssm:GetParametersByPath'],
        resources: [`arn:aws:ssm:${region}:${account}:parameter/valheim/*`],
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
          StringEquals: { 'ec2:ResourceTag/Name': 'valheim-server' },
        },
      })
    );
    ec2Role.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimAssociateEip',
        actions: ['ec2:AssociateAddress'],
        resources: ['*'],
      })
    );

    const instanceProfile = new iam.CfnInstanceProfile(this, 'ValheimInstanceProfile', {
      instanceProfileName: 'valheim-ec2-profile-cdk',
      roles: [ec2Role.roleName],
    });

    // 3. EC2 Launch Template (L1)
    const userDataRaw = fs
      .readFileSync(path.join(__dirname, '..', 'scripts', 'userdata-baked.sh'), 'utf8')
      .replace(/__REGION__/g, region)
      .replace(/__BUCKET__/g, config.savesBucket)
      .replace(/__SERVER_NAME__/g, config.serverName)
      .replace(/__WORLD_NAME__/g, config.worldName)
      .replace(/__DUCK_SUBDOMAIN__/g, config.duckSubdomain ?? '')
      .replace(/__EIP_ALLOC_ID__/g, eip.attrAllocationId)
      .replace(/__GRACE_MINUTES__/g, String(config.graceMinutes ?? 5))
      .replace(/__IDLE_MINUTES__/g, String(config.idleMinutes ?? 5));

    const launchTemplate = new ec2.CfnLaunchTemplate(this, 'ValheimLaunchTemplate', {
      launchTemplateName: 'valheim-lt-cdk',
      launchTemplateData: {
        imageId: config.amiId,
        instanceType: config.instanceType,
        securityGroupIds: [sg.attrGroupId],
        iamInstanceProfile: { arn: instanceProfile.attrArn },
        userData: cdk.Fn.base64(userDataRaw),
        instanceInitiatedShutdownBehavior: 'terminate',
        tagSpecifications: [
          {
            resourceType: 'instance',
            tags: [{ key: 'Name', value: 'valheim-server' }],
          },
        ],
      },
    });

    // 4. Lambda Execution Role (L2 IAM)
    const lambdaRole = new iam.Role(this, 'ValheimLambdaRole', {
      roleName: 'valheim-lambda-role-cdk',
      assumedBy: new iam.ServicePrincipal('lambda.amazonaws.com'),
      managedPolicies: [
        iam.ManagedPolicy.fromAwsManagedPolicyName('service-role/AWSLambdaBasicExecutionRole'),
      ],
    });

    lambdaRole.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimLambdaEc2Control',
        actions: ['ec2:RunInstances', 'ec2:DescribeInstances', 'ec2:CreateTags'],
        resources: ['*'],
      })
    );
    lambdaRole.addToPolicy(
      new iam.PolicyStatement({
        sid: 'ValheimLambdaTerminateTagged',
        actions: ['ec2:TerminateInstances'],
        resources: [`arn:aws:ec2:${region}:${account}:instance/*`],
        conditions: {
          StringEquals: { 'ec2:ResourceTag/Name': 'valheim-server' },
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

    // 5. Lambda Log Group, Function, & Function URL (L1)
    const functionName = 'valheim-launcher-cdk';

    const logGroup = new logs.CfnLogGroup(this, 'ValheimLambdaLogGroup', {
      logGroupName: `/aws/lambda/${functionName}`,
      retentionInDays: 14,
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
          LAUNCH_TOKEN: launchTokenParam.valueAsString,
          LAUNCH_TEMPLATE_NAME: launchTemplate.launchTemplateName!,
        },
      },
    });
    fn.addDependency(logGroup);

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
    new cdk.CfnOutput(this, 'StaticIp', {
      value: eip.ref,
    });
  }
}
