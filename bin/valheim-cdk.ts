#!/usr/bin/env node
import * as path from 'path';
import * as cdk from 'aws-cdk-lib';
import { ValheimStack } from '../lib/valheim-stack';
import { ValheimAmiStack } from '../lib/valheim-ami-stack';
import { ValheimMonitorStack } from '../lib/valheim-monitor-stack';
import { ValheimDataStack } from '../lib/valheim-data-stack';

const app = new cdk.App();
const env = {
  account: process.env.CDK_DEFAULT_ACCOUNT,
  region: process.env.CDK_DEFAULT_REGION,
};

new ValheimStack(app, 'ValheimStack', {
  terminationProtection: true,
  env,
  configPath: path.join(__dirname, '..', 'config', 'prod.json'),
});

new ValheimStack(app, 'ValheimGammaStack', {
  env,
  configPath: path.join(__dirname, '..', 'config', 'gamma.json'),
});

new ValheimAmiStack(app, 'ValheimAmiStack', { env });
new ValheimMonitorStack(app, 'ValheimMonitorStack', { env, terminationProtection: true });
new ValheimDataStack(app, 'ValheimDataStack', { env, terminationProtection: true, analyticsReporting: false });
