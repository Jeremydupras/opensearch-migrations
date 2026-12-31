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
if (process.argv[4] === 'parallel') {
  // Keep the VPC, roles and bucket shared. Kubernetes access, pod identity and Auto Mode nodes belong to each cluster.
  const baseName = 'migration-eks-cluster-${Stage}-${AWS::Region}';
  const clusterArn = 'arn:${AWS::Partition}:eks:${AWS::Region}:${AWS::AccountId}:cluster/';
  const trust = resources.EKSInfraMigrationsPodIdentityRole873942CE.Properties.AssumeRolePolicyDocument.Statement[0];
  trust.Condition.StringEquals['aws:RequestTag/eks-cluster-arn'] = [sub(clusterArn + baseName + '-2'), sub(clusterArn + baseName + '-3')];
  const pods = Object.values(resources).filter(resource =>
    resource.Type === 'AWS::EKS::PodIdentityAssociation' &&
    trust.Condition.StringEquals['aws:RequestTag/kubernetes-service-account'].includes(resource.Properties.ServiceAccount));
  for (const slot of [2, 3]) {
    const id = 'FleetCluster' + slot;
    const name = baseName + '-' + slot;
    const ref = { Ref: id };
    resources[id] = { Type: 'AWS::EKS::Cluster', Properties: { ...resources[cluster].Properties, Name: sub(name) } };
    for (const access of ['FleetInstallerAccess', 'FleetConsoleAccess', 'EKSInfraMigrationsEKSClusterAccountReadonlyAccess3FCE8696']) {
      resources[access + slot] = { Type: 'AWS::EKS::AccessEntry', Properties: { ...resources[access].Properties, ClusterName: ref } };
    }
    for (const { Properties } of pods) {
      const service = Properties.ServiceAccount.replaceAll('-', '');
      resources[id + service] = { Type: 'AWS::EKS::PodIdentityAssociation', Properties: { ...Properties, ClusterName: ref } };
    }
    for (const resource of Object.values(resources)) {
      const tags = resource.Properties?.Tags;
      if (Array.isArray(tags) && tags.some(t => t.Value === 'shared' && t.Key?.['Fn::Join']?.[1]?.[0] === 'kubernetes.io/cluster/migration-eks-cluster-')) {
        tags.push({ Key: sub('kubernetes.io/cluster/' + name), Value: 'shared' });
      }
    }
  }
  // CDK path annotations are diagnostic metadata. Keep direct CloudFormation uploads below 51,200 bytes.
  for (const resource of Object.values(resources)) {
    if (resource.Metadata) delete resource.Metadata['aws:cdk:path'];
    if (resource.Metadata && !Object.keys(resource.Metadata).length) delete resource.Metadata;
  }
}
fs.writeFileSync(path, JSON.stringify(template));
