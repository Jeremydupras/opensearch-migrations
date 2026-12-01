import { Aws, CfnCondition, CfnParameter, Fn, IAspect, Stack } from 'aws-cdk-lib';
import { CfnRole } from 'aws-cdk-lib/aws-iam';
import { IConstruct } from 'constructs';

export const CI_TIER_TAG_KEY = 'ci-tier';
export const CI_TIER_RUNTIME = 'runtime';
export const CI_TIER_SERVICE = 'service';

export function ciTierFor(assumeRolePolicy: unknown): string {
    return JSON.stringify(assumeRolePolicy).includes('pods.eks.amazonaws.com') ? CI_TIER_RUNTIME : CI_TIER_SERVICE;
}

export class CiTierAspect implements IAspect {
    private readonly conditions = new Map<Stack, CfnCondition>();

    constructor(private readonly deployedByCi: CfnParameter) {}

    visit(node: IConstruct): void {
        if (!(node instanceof CfnRole)) {
            return;
        }
        const stack = Stack.of(node);
        const tier = ciTierFor(stack.resolve(node.assumeRolePolicyDocument));
        node.addPropertyOverride(
            'Tags',
            Fn.conditionIf(this.conditionIn(stack).logicalId, [{ Key: CI_TIER_TAG_KEY, Value: tier }], Aws.NO_VALUE),
        );
    }

    private conditionIn(stack: Stack): CfnCondition {
        let condition = this.conditions.get(stack);
        if (condition === undefined) {
            condition = new CfnCondition(stack, 'DeployedByCiCondition', {
                expression: Fn.conditionEquals(this.deployedByCi.valueAsString, 'true'),
            });
            this.conditions.set(stack, condition);
        }
        return condition;
    }
}
