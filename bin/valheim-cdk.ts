#!/usr/bin/env node
import * as cdk from 'aws-cdk-lib';
import { ValheimStack } from '../lib/valheim-stack';
import { ValheimAmiStack } from '../lib/valheim-ami-stack';

const app = new cdk.App();
const env = {
  account: process.env.CDK_DEFAULT_ACCOUNT,
  region: process.env.CDK_DEFAULT_REGION,
};

new ValheimStack(app, 'ValheimStack', { env });
new ValheimAmiStack(app, 'ValheimAmiStack', { env });
