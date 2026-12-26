#!/bin/bash
# Read-only. Lists valheim pieces that belong to no CloudFormation stack, plus untagged EIPs.
# Usage: leftovers.sh
set -uo pipefail
main() {
  local R="--region us-west-2" x
  owner() { aws cloudformation describe-stack-resources $R --physical-resource-id "$1" --query 'StackResources[0].StackName' --output text 2>/dev/null || echo NO_STACK; }
  show() { local t=$1; shift; for x in "$@"; do [ "$(owner "$x")" = NO_STACK ] && echo "$t $x"; done; }
  show ROLE $(aws iam list-roles --query "Roles[?contains(RoleName,'alheim')].RoleName" --output text | tr '\t' '\n' | grep -v '^AWSReservedSSO_')
  show PROFILE $(aws iam list-instance-profiles --query "InstanceProfiles[?contains(InstanceProfileName,'alheim')].InstanceProfileName" --output text)
  show SG $(aws ec2 describe-security-groups $R --query "SecurityGroups[?contains(GroupName,'alheim')].GroupId" --output text)
  show LAMBDA $(aws lambda list-functions $R --query "Functions[?contains(FunctionName,'alheim')].FunctionName" --output text)
  show TEMPLATE $(aws ec2 describe-launch-templates $R --query "LaunchTemplates[?contains(LaunchTemplateName,'alheim')].LaunchTemplateId" --output text)
  show LOGS $(aws logs describe-log-groups $R --query "logGroups[?contains(logGroupName,'valheim')].logGroupName" --output text)
  aws ec2 describe-addresses $R --query 'Addresses[?Tags==null].[AllocationId,PublicIp]' --output text | sed 's/^/UNTAGGED_EIP /'
  aws iam list-policies --scope Local --query "Policies[?contains(PolicyName,'alheim')].PolicyName" --output text | tr '\t' '\n' | grep -v '^valheim-cfn-' | sed 's/^/POLICY_NOT_IN_CODE /'
  echo LEFTOVERS_DONE
}
main "$@"; exit
