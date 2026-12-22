# Welcome to your CDK TypeScript project

This is a blank project for CDK development with TypeScript.

The `cdk.json` file tells the CDK Toolkit how to execute your app.

## Useful commands

* `npm run build`   type-check the project
* `npm run watch`   watch for changes and type-check
* `npm run test`    perform the jest unit tests
* `npx cdk deploy`  deploy this stack to your default AWS account/region
* `npx cdk diff`    compare deployed stack with current state
* `npx cdk synth`   emits the synthesized CloudFormation template

## Bootstrap (Root only)

The CDK exec role uses the focused policies in `bootstrap/template.yaml`. Never run `cdk bootstrap` without `--template`; the default attaches AdministratorAccess.

```
npx cdk bootstrap aws://034362040529/us-west-2 --template bootstrap/template.yaml
```
