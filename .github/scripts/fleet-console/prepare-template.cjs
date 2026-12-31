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
        Principal: { AWS: [
          sub('arn:${AWS::Partition}:iam::${AWS::AccountId}:role/ci-GHA-CFN-provision'),
          sub('arn:${AWS::Partition}:iam::${AWS::AccountId}:role/ci-GHA-CFN-cleanup'),
        ] },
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
template.Outputs.FleetConsoleInstallerArn = { Value: { 'Fn::GetAtt': [installer, 'Arn'] } };
if (process.argv[3] === 'true') {
  // Only this hook-approved variant grants the shared lease storage capability. Remove the release role's
  // other permissions before marking it for lease storage.
  const pod = resources.EKSInfraMigrationsPodIdentityRole873942CE.Properties;
  delete pod.ManagedPolicyArns;
  pod.Tags = [{ Key: 'fleet-component', Value: 'lease-storage' }];
  pod.AssumeRolePolicyDocument.Statement[0].Condition = { StringEquals: {
    'aws:RequestTag/eks-cluster-arn': sub('arn:${AWS::Partition}:eks:${AWS::Region}:${AWS::AccountId}:cluster/migration-eks-cluster-${Stage}-${AWS::Region}'),
    'aws:RequestTag/kubernetes-namespace': 'ma',
    'aws:RequestTag/kubernetes-service-account': ['fleet-test-storage', 'migrations-service-account',
      'migration-console-access-role', 'argo-workflow-executor', 'argo-test-workflow-executor', 'otel-collector'],
  } };
  delete resources.EKSInfraMigrationsPodIdentityRoleDefaultPolicy701D83EF;
  const bucket = 'arn:${AWS::Partition}:s3:::migrations-default-${AWS::AccountId}-${Stage}-${AWS::Region}';
  const serviceAccount = 'aws:PrincipalTag/kubernetes-service-account';
  const storage = { StringNotEquals: { [serviceAccount]: 'otel-collector' } };
  resources.EKSInfraMigrationsPodIdentityPolicy66E9CD0D.Properties.PolicyDocument.Statement = [
    { Effect: 'Allow', Action: ['s3:GetBucketLocation', 's3:ListBucket', 's3:ListBucketMultipartUploads'],
      Resource: sub(bucket), Condition: storage },
    { Effect: 'Allow', Action: ['s3:GetObject', 's3:PutObject', 's3:DeleteObject', 's3:AbortMultipartUpload',
      's3:ListMultipartUploadParts'], Resource: sub(bucket + '/*'), Condition: storage },
    { Effect: 'Allow', Action: ['cloudwatch:ListMetrics', 'cloudwatch:GetMetricData'], Resource: '*',
      Condition: { StringEquals: { [serviceAccount]: 'migration-console-access-role', 'aws:RequestedRegion': sub('${AWS::Region}') } } },
    { Effect: 'Allow', Action: 'logs:PutLogEvents',
      Resource: sub('arn:${AWS::Partition}:logs:${AWS::Region}:${AWS::AccountId}:log-group:/ci-fleet/migration-metrics:log-stream:workloads'),
      Condition: { StringEquals: { [serviceAccount]: 'otel-collector' } } },
  ];
  const { Properties, DependsOn, Type } = resources.EKSInfraMigrationConsolePodIdentityAssociationBCF7460B;
  resources.FleetTestStorageIdentity = { Type, DependsOn, Properties: { ...Properties, ServiceAccount: 'fleet-test-storage' } };
}
const slot = process.argv[4] ?? '1';
if (!['1', '2', '3'].includes(slot)) throw new Error('Unknown fleet infrastructure slot');
if (slot !== '1') {
  if (process.argv[3] !== 'true') throw new Error('Migration clusters require scoped storage');
  // Each migration VPC has three private subnets and its own public NAT.
  for (const [id, resource] of Object.entries(resources)) {
    if (resource.Type === 'AWS::EC2::Route' && resource.Properties.NatGatewayId) {
      resource.Properties.NatGatewayId = { Ref: 'VpcPublicSubnet1NATGateway4D7517AA' };
    }
    if (id.startsWith('VpcPublicSubnet2') || id.startsWith('VpcPublicSubnet3')) {
      if (['AWS::EC2::EIP', 'AWS::EC2::NatGateway'].includes(resource.Type)) delete resources[id];
    }
  }
  delete template.Outputs.MigrationsExportString.Export;
}
// Update every reference, including role trust, subnet tags and CloudFormation outputs.
let body = JSON.stringify(template);
if (slot !== '1') {
  body = body.replaceAll('migration-eks-cluster-', `migration-eks-slot00${slot}-`)
    .replaceAll('migrations-default-', `migrations-slot00${slot}-`)
    .replaceAll('migration-ecr-', `migration-ecr${slot}-`)
    .replaceAll('10.212.', `10.${211 + Number(slot)}.`);
}
fs.writeFileSync(path, body);
