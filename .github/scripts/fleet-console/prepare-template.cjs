// Extend the verified 3.4.2 release. The fleet hook checks the digest of the result.
const fs = require('node:fs');
const path = process.argv[2];
const template = JSON.parse(fs.readFileSync(path, 'utf8'));
const resources = template.Resources;
const cluster = 'EKSInfraMigrationsEKSCluster9232A360';
const installer = 'EKSInfraMigrationsEKSClusterFleetConsoleInstaller';
const sub = (value) => ({ 'Fn::Sub': value });

// The shared provision role must never become cluster administrator by creating the cluster.
resources[cluster].Properties.AccessConfig.BootstrapClusterCreatorAdminPermissions = false;
resources[installer] = {
  Type: 'AWS::IAM::Role',
  Properties: {
    Tags: [{ Key: 'fleet-component', Value: 'console-installer' }],
    AssumeRolePolicyDocument: {
      Version: '2012-10-17',
      Statement: [{
        Effect: 'Allow',
        Principal: { AWS: sub('arn:${AWS::Partition}:iam::${AWS::AccountId}:role/ci-GHA-CFN-provision') },
        Action: 'sts:AssumeRole',
        Condition: { StringEquals: { 'aws:PrincipalTag/fleet-lease-id': sub('L${Stage}') } },
      }],
    },
  },
};
resources.FleetInstallerAccess = {
  Type: 'AWS::EKS::AccessEntry',
  Properties: {
    ClusterName: { Ref: cluster },
    PrincipalArn: { 'Fn::GetAtt': [installer, 'Arn'] },
    Type: 'STANDARD',
    AccessPolicies: [{
      PolicyArn: sub('arn:${AWS::Partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy'),
      AccessScope: { Type: 'cluster' },
    }],
  },
};
resources.FleetConsoleAccess = {
  Type: 'AWS::EKS::AccessEntry',
  Properties: {
    ClusterName: { Ref: cluster },
    PrincipalArn: sub('arn:${AWS::Partition}:iam::${AWS::AccountId}:role/ci-runtime'),
    Type: 'STANDARD',
  },
};
resources.FleetCleanupAccess = {
  ...resources.FleetConsoleAccess,
  Properties: {
    ...resources.FleetConsoleAccess.Properties,
    PrincipalArn: sub('arn:${AWS::Partition}:iam::${AWS::AccountId}:role/ci-GHA-CFN-cleanup'),
  },
};
template.Outputs.FleetConsoleInstallerArn = { Value: { 'Fn::GetAtt': [installer, 'Arn'] } };
fs.writeFileSync(path, JSON.stringify(template));
