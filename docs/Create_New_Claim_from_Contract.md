# Developer Documentation — Restricted Contract Warning Changes

**Flow:** `Create New Claim from Contract` (`Create_New_Claim_from_Contract`)  
**Source File:** [Create_New_Claim_from_Contract.flow-meta.xml](../force-app/main/default/flows/Create_New_Claim_from_Contract.flow-meta.xml)  
**Commit:** `4806835`

---

## 1. What Changed & Why

- **Initial Change:** Added a contract status check (`In Waiting`, `Cancelled`, `Expired`) after `Get_Contract`. Management users (`Manager` / `Executive`) saw a warning screen with a `Continue` override, while Adjusters hit a hard-stop screen.
- **Final Requirement Update (QA/UAT):** Stakeholders requested warning Adjusters instead of blocking them. The flow was updated so **both Management and Adjusters** see the same warning screen and can proceed with claim creation.

---

## 2. Flow Changes (`Create_New_Claim_from_Contract`)

### Routing Update
- **`Get_Contract`** now connects to **`Contract_Status`** instead of going directly to `Check_Funding_Status`.

### New Elements Added

1. **Decision: `Contract_Status`**
   - **Rule (`Status_Check`, OR logic):** Checks if `Get_Contract.Status` equals:
     - `In Waiting`
     - `Cancelled`
     - `Expired`
   - **Match:** Routes to `For_Management_level_users`.
   - **Default Outcome:** Routes directly to `Check_Funding_Status` (no warning).

2. **Decision: `For_Management_level_users`**
   - **Rule (`Management_User`, OR logic):** Checks if `$UserRole.Name` equals `Manager` or `Executive`.
   - **Current Behavior:** Both `Management_User` and `Default Outcome` (Adjusters / other roles) route to the `Management_Level_User` screen.

3. **Screen: `Management_Level_User`**
   - **Display Text (`Warning_Text`):**
     > **Warning: `{!Get_Contract.Status}` Contract**  
     > Click Continue to authorize the override and proceed with creating a claim.
   - **Navigation:** Next button labeled **Continue** (`allowBack = false`, `allowFinish = true`, `allowPause = true`), connecting to `Check_Funding_Status`.

4. **Unused Constants & Variables (Added in Metadata)**
   - **Constants:** `Adjuster_CSR` (`"Adjuster_CSR"`), `Manager_and_Above_Roles` (`"Manager_and_Above_Roles"`).
   - **Variables:** `GetUserGroupName` (String, Input), `currentItem_Filter_Adjuster_CSR_Group` (`Group`), `currentItem_Filter_Management_Group` (`Group`).
   - *(Not referenced by any active flow decision or screen.)*

---

## 3. Profile Permission Change (Org Configuration)

- Granted **Read** and **Create** object permissions on `Customer_Notification_Outbox__c` to:
  - `Claims Adjuster / Customer Service Reps`
  - `Adjuster and CSR Management`
- **Reason:** Claim creation triggers a backend notification write that previously failed for non-admin users even on Active contracts.

---

## 4. Developer Notes

- **Audit / Approval:** Clicking **Continue** on `Management_Level_User` currently proceeds straight to `Check_Funding_Status`; no override audit field, log record, or approval process is triggered in the flow XML.
- **Re-enabling Adjuster Block:** To restore the hard-stop for Adjusters later, point the `Default Outcome` of `For_Management_level_users` to a separate blocker screen.
