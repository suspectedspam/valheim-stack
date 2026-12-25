import * as cdk from 'aws-cdk-lib';
import { Construct } from 'constructs';
import * as sns from 'aws-cdk-lib/aws-sns';
import * as subs from 'aws-cdk-lib/aws-sns-subscriptions';
import * as kms from 'aws-cdk-lib/aws-kms';
import * as iam from 'aws-cdk-lib/aws-iam';
import * as lambda from 'aws-cdk-lib/aws-lambda';
import * as logs from 'aws-cdk-lib/aws-logs';
import * as events from 'aws-cdk-lib/aws-events';
import * as targets from 'aws-cdk-lib/aws-events-targets';
import * as ssm from 'aws-cdk-lib/aws-ssm';
import * as budgets from 'aws-cdk-lib/aws-budgets';
import * as ce from 'aws-cdk-lib/aws-ce';

const EMAIL_PARAM = '/valheim/monitor/email';
const WEBHOOK_PARAM = '/valheim/monitor/discord_webhook';

export class ValheimMonitorStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props?: cdk.StackProps) {
    super(scope, id, props);
    cdk.Tags.of(this).add('Project', 'valheim', { excludeResourceTypes: ['AWS::CE::AnomalyMonitor', 'AWS::CE::AnomalySubscription'] });
    cdk.Tags.of(this).add('Stage', 'monitor', { excludeResourceTypes: ['AWS::CE::AnomalyMonitor', 'AWS::CE::AnomalySubscription'] });

    const email = ssm.StringParameter.valueForStringParameter(this, EMAIL_PARAM);

    const topic = new sns.Topic(this, 'AlertsTopic', {
      topicName: 'valheim-alerts',
      masterKey: kms.Alias.fromAliasName(this, 'SnsAwsKey', 'alias/aws/sns'),
    });
    topic.addSubscription(new subs.EmailSubscription(email));

    const logGroup = new logs.LogGroup(this, 'MonitorLogGroup', {
      logGroupName: '/aws/lambda/valheim-monitor',
      retention: logs.RetentionDays.TWO_WEEKS,
      removalPolicy: cdk.RemovalPolicy.DESTROY,
    });

    const role = new iam.Role(this, 'MonitorRole', {
      roleName: 'valheim-monitor-role',
      assumedBy: new iam.ServicePrincipal('lambda.amazonaws.com'),
    });
    logGroup.grantWrite(role);
    role.addToPolicy(new iam.PolicyStatement({
      sid: 'DescribeServersAndEips',
      actions: ['ec2:DescribeInstances', 'ec2:DescribeAddresses'],
      resources: ['*'],
    }));
    role.addToPolicy(new iam.PolicyStatement({
      sid: 'ListStacks',
      actions: ['cloudformation:DescribeStacks', 'cloudformation:ListStacks'],
      resources: ['*'],
    }));
    role.addToPolicy(new iam.PolicyStatement({
      sid: 'DeleteExpiredGammaStack',
      actions: ['cloudformation:DeleteStack'],
      resources: [`arn:aws:cloudformation:${this.region}:${this.account}:stack/ValheimGammaStack/*`],
    }));
    role.addToPolicy(new iam.PolicyStatement({
      sid: 'TerminateGammaServers',
      actions: ['ec2:TerminateInstances'],
      resources: [`arn:aws:ec2:${this.region}:${this.account}:instance/*`],
      conditions: { StringEquals: { 'ec2:ResourceTag/Stage': 'gamma' } },
    }));
    role.addToPolicy(new iam.PolicyStatement({
      sid: 'ReadWebhook',
      actions: ['ssm:GetParameter'],
      resources: [`arn:aws:ssm:${this.region}:${this.account}:parameter${WEBHOOK_PARAM}`],
    }));
    role.addToPolicy(new iam.PolicyStatement({
      sid: 'DecryptViaSsm',
      actions: ['kms:Decrypt'],
      resources: [`arn:aws:kms:${this.region}:${this.account}:key/*`],
      conditions: { StringEquals: { 'kms:ViaService': `ssm.${this.region}.amazonaws.com` } },
    }));

    const fn = new lambda.Function(this, 'MonitorFunction', {
      functionName: 'valheim-monitor',
      runtime: lambda.Runtime.PYTHON_3_12,
      handler: 'monitor.handler',
      code: lambda.Code.fromAsset('lambda-monitor'),
      timeout: cdk.Duration.seconds(30),
      memorySize: 128,
      role,
      logGroup,
      environment: {
        TOPIC_ARN: topic.topicArn,
        WEBHOOK_PARAM,
        PROD_LIMIT_MIN: '360',
        GAMMA_LIMIT_MIN: '15',
        GAMMA_STACK_LIMIT_MIN: '25',
        WINDOW_MIN: '5',
      },
    });
    topic.grantPublish(fn);

    new events.Rule(this, 'MonitorSchedule', {
      ruleName: 'valheim-monitor-every-5m',
      schedule: events.Schedule.rate(cdk.Duration.minutes(5)),
      targets: [new targets.LambdaFunction(fn, { retryAttempts: 2 })],
    });

    const subscribers = [{ subscriptionType: 'EMAIL', address: email }];
    new budgets.CfnBudget(this, 'MonthlyBudget', {
      budget: {
        budgetName: 'valheim-monthly',
        budgetType: 'COST',
        timeUnit: 'MONTHLY',
        budgetLimit: { amount: 10, unit: 'USD' },
      },
      notificationsWithSubscribers: [
        { notification: { notificationType: 'ACTUAL', comparisonOperator: 'GREATER_THAN', threshold: 80, thresholdType: 'PERCENTAGE' }, subscribers },
        { notification: { notificationType: 'FORECASTED', comparisonOperator: 'GREATER_THAN', threshold: 100, thresholdType: 'PERCENTAGE' }, subscribers },
      ],
    });
      // Cost Anomaly Detection: AWS's default monitor and subscription, imported.
    // Tags are excluded above because ResourceTags is create-only (a change would replace them).
    const anomalyMonitor = new ce.CfnAnomalyMonitor(this, 'CostAnomalyMonitor', {
      monitorName: 'Default-Services-Monitor',
      monitorType: 'DIMENSIONAL',
      monitorDimension: 'SERVICE',
    });
    anomalyMonitor.applyRemovalPolicy(cdk.RemovalPolicy.RETAIN);

    const anomalySubscription = new ce.CfnAnomalySubscription(this, 'CostAnomalySubscription', {
      subscriptionName: 'Default-Services-Subscription',
      frequency: 'DAILY',
      monitorArnList: [`arn:aws:ce::${this.account}:anomalymonitor/8152fd7f-5ac2-4097-be60-8a5bbcdb9f5e`],
      subscribers: [{ address: email, type: 'EMAIL' }],
      thresholdExpression: JSON.stringify({
        And: [
          { Dimensions: { Key: 'ANOMALY_TOTAL_IMPACT_ABSOLUTE', Values: ['100.0'], MatchOptions: ['GREATER_THAN_OR_EQUAL'] } },
          { Dimensions: { Key: 'ANOMALY_TOTAL_IMPACT_PERCENTAGE', Values: ['40.0'], MatchOptions: ['GREATER_THAN_OR_EQUAL'] } },
        ],
      }),
    });
    anomalySubscription.applyRemovalPolicy(cdk.RemovalPolicy.RETAIN);
  }
}
