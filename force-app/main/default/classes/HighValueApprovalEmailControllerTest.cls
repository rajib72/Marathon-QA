@IsTest
private class HighValueApprovalEmailControllerTest {
    @IsTest
    static void testGetWorkItemUrl() {
        Claim testClaim = new Claim(
            Name = 'Test-Claim-Link'
        );
        insert testClaim;

        Test.startTest();
        HighValueApprovalEmailController ctrl = new HighValueApprovalEmailController();
        ctrl.claimId = testClaim.Id;
        String urlWithClaim = ctrl.getWorkItemUrl();

        ctrl.claimId = null;
        String urlNull = ctrl.getWorkItemUrl();
        Test.stopTest();

        System.assertNotEquals(null, urlWithClaim);
        System.assertNotEquals(null, urlNull);
    }
}
