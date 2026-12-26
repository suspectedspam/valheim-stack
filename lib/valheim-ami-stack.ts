import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as iam from 'aws-cdk-lib/aws-iam';
import * as imagebuilder from 'aws-cdk-lib/aws-imagebuilder';
import * as logs from 'aws-cdk-lib/aws-logs';

export class ValheimAmiStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props?: cdk.StackProps) {
    super(scope, id, props);
    cdk.Tags.of(this).add('Project', 'valheim');
    cdk.Tags.of(this).add('Stage', 'ami');
    this.tags.setTag('Project', 'valheim');
    this.tags.setTag('Stage', 'ami');

    const region = this.region;

    const builderRole = new iam.Role(this, 'ValheimAmiBuilderRole', {
      roleName: 'valheim-ami-builder-role-cdk',
      assumedBy: new iam.ServicePrincipal('ec2.amazonaws.com'),
      managedPolicies: [
        iam.ManagedPolicy.fromAwsManagedPolicyName('AmazonSSMManagedInstanceCore'),
        iam.ManagedPolicy.fromAwsManagedPolicyName('EC2InstanceProfileForImageBuilder'),
      ],
    });

    const builderProfile = new iam.CfnInstanceProfile(this, 'ValheimAmiBuilderProfile', {
      instanceProfileName: 'valheim-ami-builder-profile-cdk',
      roles: [builderRole.roleName],
    });

    const valheimComponent = new imagebuilder.CfnComponent(this, 'ValheimBinariesComponent', {
      name: 'valheim-server-binaries',
      platform: 'Linux',
      version: '1.0.0',
      description: 'Installs SteamCMD, AWS CLI, and Valheim dedicated server binaries',
      data: [
        'name: valheim-server-binaries',
        'description: Install SteamCMD, AWS CLI, and Valheim dedicated server',
        'schemaVersion: 1.0',
        'phases:',
        '  - name: build',
        '    steps:',
        '      - name: InstallDependencies',
        '        action: ExecuteBash',
        '        inputs:',
        '          commands:',
        '            - set -euo pipefail',
        '            - export DEBIAN_FRONTEND=noninteractive',
        '            - dpkg --add-architecture i386',
        '            - apt-get update -y',
        '            - apt-get install -y software-properties-common curl unzip python3 libsdl2-2.0-0 lib32gcc-s1',
        '            - add-apt-repository -y multiverse',
        '            - apt-get update -y',
        '            - echo steam steam/question select "I AGREE" | debconf-set-selections',
        '            - echo steam steam/license note "" | debconf-set-selections',
        '            - apt-get install -y steamcmd',
        '            - curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip',
        '            - unzip -q /tmp/awscliv2.zip -d /tmp',
        '            - /tmp/aws/install',
        '            - rm -rf /tmp/aws /tmp/awscliv2.zip',
        '      - name: InstallValheim',
        '        action: ExecuteBash',
        '        inputs:',
        '          commands:',
        '            - set -euo pipefail',
        '            - id -u steam &>/dev/null || useradd -m -s /bin/bash steam',
        '            - mkdir -p /home/steam/valheim',
        '            - chown -R steam:steam /home/steam/valheim',
        '            - su - steam -c "/usr/games/steamcmd +force_install_dir /home/steam/valheim +login anonymous +app_update 896660 validate +quit"',
      ].join('\n'),
    });

    const recipe = new imagebuilder.CfnImageRecipe(this, 'ValheimImageRecipe', {
      name: 'valheim-server-recipe',
      version: '1.0.0',
      parentImage: `arn:aws:imagebuilder:${region}:aws:image/ubuntu-server-24-lts-x86/x.x.x`,
      components: [{ componentArn: valheimComponent.attrArn }],
      blockDeviceMappings: [
        {
          deviceName: '/dev/sda1',
          ebs: {
            volumeSize: 20,
            volumeType: 'gp3',
            deleteOnTermination: true,
          },
        },
      ],
    });

    const infraConfig = new imagebuilder.CfnInfrastructureConfiguration(this, 'ValheimBuilderInfra', {
      name: 'valheim-builder-infra',
      instanceProfileName: builderProfile.instanceProfileName!,
      instanceTypes: ['t3a.large'],
      terminateInstanceOnFailure: true,
      instanceMetadataOptions: { httpTokens: 'required' },
    });
    infraConfig.addResourceDependency(builderProfile);

    const distConfig = new imagebuilder.CfnDistributionConfiguration(this, 'ValheimBuilderDist', {
      name: 'valheim-builder-dist',
      distributions: [
        {
          region,
          amiDistributionConfiguration: {
            Name: 'valheim-server-{{ imagebuilder:buildDate }}',
            Description: 'Valheim dedicated server pre-baked with SteamCMD and binaries',
            AmiTags: { Project: 'valheim', Stage: 'ami' },
          },
        },
      ],
    });

    const pipeline = new imagebuilder.CfnImagePipeline(this, 'ValheimImagePipeline', {
      name: 'valheim-ami-pipeline',
      imageRecipeArn: recipe.attrArn,
      infrastructureConfigurationArn: infraConfig.attrArn,
      distributionConfigurationArn: distConfig.attrArn,
      status: 'ENABLED',
    });

    // Image Builder writes these on each build. Imported as-is; retention set in code.
    new logs.LogGroup(this, 'ImageBuilderPipelineLogs', {
      logGroupName: '/aws/imagebuilder/pipeline/valheim-ami-pipeline',
      retention: logs.RetentionDays.ONE_MONTH,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });
    new logs.LogGroup(this, 'ImageBuilderRecipeLogs', {
      logGroupName: '/aws/imagebuilder/valheim-server-recipe',
      retention: logs.RetentionDays.ONE_MONTH,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    new cdk.CfnOutput(this, 'ImagePipelineArn', {
      value: pipeline.attrArn,
    });
  }
}
