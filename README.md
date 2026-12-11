# Lab 35 — Troubleshoot a GPO WMI filter

A GPO is linked, enabled, and scoped correctly, and it still skips a server. The cause is its WMI filter: a query each computer runs on itself to decide whether the GPO applies.

You deploy a small Active Directory environment in your own Azure subscription: a domain controller, **DC01**, and a member server, **APP01**. A script breaks something in one of 3 ways. Each break comes with a ticket. You investigate with the same tools admins use at work, fix the cause, and run a verifier that reports `PASS` or `FAIL`.

## What you'll learn

A WMI filter is a WQL query attached to a GPO. When a computer processes the GPO, it runs the query against itself. If the query returns anything, the GPO applies. If it returns nothing, **or fails with an error**, the GPO is skipped, and `gpresult` lists it as filtered out.

The most common filter checks `Win32_OperatingSystem`:

| Property | Use |
|---|---|
| `ProductType` | `1` workstation, `2` domain controller, `3` member server |
| `Version` | `10.0.17763` is Windows Server 2019, `10.0.20348` is Windows Server 2022 |

You'll learn to read a filter, test its query on the target computer with `Get-CimInstance`, and fix it without widening the GPO's scope.

Microsoft's reference: [Group Policy processing](https://learn.microsoft.com/windows-server/identity/ad-ds/manage/group-policy/group-policy-processing).

## The environment

```text
corp.example.test
└── Corp
    ├── Servers         ← APP01 (Windows Server 2022). "Corp Server Baseline" is linked here.
    └── Workstations
```

**Corp Server Baseline** sets the "Corp Server Notice" logon banner. Its WMI filter, **Member servers only**, keeps it off workstations and domain controllers. When everything works, APP01 shows the server banner when you log on.

## 1. Deploy the lab

You need:

- An Azure subscription where you can create a resource group, two Windows VMs, networking, and VM Run Commands
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.7 or later and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- A Remote Desktop client
- Your current public IPv4 address (search "what is my IP")

Run these commands locally from the repository root:

```sh
az login
terraform init
terraform apply
```

Enter your Azure subscription ID and your public IPv4 address with `/32` on the end, for example `203.0.113.42/32`. Review the plan and approve it.

Terraform creates both VMs, promotes DC01 to a new forest, joins APP01 to the domain, and builds the GPO and its WMI filter. Each VM restarts once on its own. **The whole apply takes about 30–45 minutes.** Azure charges apply while the lab exists.

When it finishes, get your connection details:

```sh
terraform output -raw dc_rdp_address
terraform output -raw app01_rdp_address
terraform output -raw domain_admin_password
```

Run the password command in a private terminal. Terraform state holds the generated passwords, so keep state, plans, and passwords private until teardown is complete.

## 2. Connect

Use Remote Desktop to connect to both servers as `CORP\Administrator` with the domain admin password:

- **DC01** is where you run the lab script and make most changes.
- **APP01** is the server where users hit the problem.

The logon banner on APP01 shows whether Corp Server Baseline applied. Sign out and reconnect to see the current banner.

## 3. Work a ticket

On DC01, open **Windows PowerShell as Administrator** and start a scenario:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
```

The script breaks the environment and prints the ticket. Then:

1. Reproduce the symptom.
2. Collect evidence (see the tools below).
3. Find the cause and fix it.
4. Check your fix:

   ```powershell
   C:\Lab\Invoke-Lab.ps1 -Action Verify
   ```

Verify runs the filter's query on DC01 and APP01, refreshes policy on APP01, and checks the banner. The filter must still match member servers only. A fix that works only by breaking something else fails.

Work through scenarios 1 to 3. Each `Break` starts from a clean, healthy state.

| Scenario | Ticket |
|---|---|
| 1 | The first Windows Server 2022 server doesn't get the server baseline |
| 2 | After a filter "cleanup", no server gets the baseline |
| 3 | A hand-edited filter makes APP01 skip the GPO |

Stuck? The answers and explanations are in [SOLUTIONS.md](SOLUTIONS.md). Try each ticket on your own first.

### Tools to use

On **APP01**, in an elevated Command Prompt or PowerShell window:

| Command | What it tells you |
|---|---|
| `gpresult /r /scope computer` | Which GPOs applied, which were filtered out, and why |
| `gpresult /h C:\gp.html` | Full report, including which GPO **won** each setting |
| `gpupdate /force` | Reapply policy now |

On **DC01**, open **Group Policy Management** (`gpmc.msc`). **Group Policy Results** runs the same report as `gpresult` for APP01, from DC01.

To see a GPO's filter in GPMC, select the GPO and look at **WMI Filtering** on its **Scope** tab. Every filter is listed under **WMI Filters** in the forest tree, where you can edit its query.

Test a query on the computer it targets. On APP01:

```powershell
Get-CimInstance -Query 'SELECT * FROM Win32_OperatingSystem WHERE ProductType = "3"'
Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, ProductType
```

If the first command returns a result, the filter is true on that computer.

### Start over

If you get lost or break something else, restore the healthy state:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Reset
```

## 4. Tear down

From your local repository, record the resource group name, then destroy everything. Enter the same values you used to deploy.

```sh
terraform output -raw resource_group_name
terraform destroy
az group exists --name YOUR_LAB_RESOURCE_GROUP --subscription YOUR_SUBSCRIPTION_ID
```

The last command should print `false`. After teardown, delete local state backups, saved plans, and any copies of the passwords.

## Troubleshooting the lab itself

- **Apply fails at a Run Command step** (`initialize-forest`, `join-domain`, or `initialize-lab`). Read that step's output in the Azure portal: open the VM, then **Operations → Run command**. From the command line: `az vm run-command show --resource-group YOUR_LAB_RESOURCE_GROUP --vm-name lab35-dc --name initialize-lab --expand instanceView`. Steps on APP01 use `--vm-name lab35-app01`. Run `terraform apply` again to retry; finished steps are skipped.
- **RDP times out.** Make sure both VMs are running and that your public IP still matches the `/32` you entered. If it changed, run `terraform apply` with the new address.
- **You can't log on to APP01 with a domain account.** Log on as `.\labbootstrap` with `terraform output -raw bootstrap_password`, then check that APP01 can reach DC01.
- **Verify says it can't reach APP01.** Wait for APP01 to finish any restart and try again.
- **Terraform reports a VM size restriction.** Pick a size or region your subscription allows: `-var 'vm_size=YOUR_SIZE'`, `-var 'member_vm_size=YOUR_SIZE'`, or `-var 'location=YOUR_REGION'`. Use the same values at teardown.

## Safety notes

- Inbound RDP is allowed only from the single IP address you enter. Everything else from the internet is denied. No scenario changes the network rules or Remote Desktop.
- Each VM reaches the internet outbound through its own public IP (for Windows Update and activation). Nothing from the internet can start a connection to the VMs except RDP from your IP.
- All names, accounts, passwords, and the `corp.example.test` domain are fictional. Test account passwords the lab prints are for this lab only.

To check the Terraform configuration locally, run `terraform fmt -check -recursive`, `terraform validate`, and `terraform test` after `terraform init`.

## License

[MIT](LICENSE)
