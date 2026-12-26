import * as path from 'path';
import * as cdk from 'aws-cdk-lib';
import { Template, Match } from 'aws-cdk-lib/assertions';
import { ValheimStack } from '../lib/valheim-stack';
import { ValheimDataStack } from '../lib/valheim-data-stack';

const env = { account: '034362040529', region: 'us-west-2' };
const prod = () => Template.fromStack(new ValheimStack(new cdk.App(), 'P', {
  env,
  configPath: path.join(__dirname, '..', 'config', 'prod.json'),
}));

test('saves bucket keeps its logical ID and is retained', () => {
  const t = Template.fromStack(new ValheimDataStack(new cdk.App(), 'D', { env }));
  const ids = Object.keys(t.findResources('AWS::S3::Bucket'));
  expect(ids).toHaveLength(1);
  expect(ids[0]).toMatch(/^SavesBucket[0-9A-F]{8}$/);
  t.hasResource('AWS::S3::Bucket', { DeletionPolicy: 'Retain', UpdateReplacePolicy: 'Retain' });
});

test('server requires IMDSv2 and an encrypted root volume', () => {
  prod().hasResourceProperties('AWS::EC2::LaunchTemplate', {
    LaunchTemplateData: Match.objectLike({
      MetadataOptions: { HttpTokens: 'required', HttpEndpoint: 'enabled' },
      BlockDeviceMappings: [Match.objectLike({ Ebs: Match.objectLike({ Encrypted: true }) })],
    }),
  });
});

test('launcher runs instances only from its launch template', () => {
  prod().hasResourceProperties('AWS::IAM::Policy', {
    PolicyDocument: Match.objectLike({
      Statement: Match.arrayWith([Match.objectLike({
        Sid: 'ValheimLambdaRunFromTemplate',
        Condition: { ArnLike: { 'ec2:LaunchTemplate': Match.anyValue() } },
      })]),
    }),
  });
});
