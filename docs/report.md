# Gym Tracker: delivery report

## 1. Context and objectives

### What the application does

Franco goes to the gym three times a week. He follows an 8-week training program. For every
exercise the program gives a target, for example 3 sets of 10 reps at 60 kg.

The program is built on progressive overload. To keep getting stronger, the muscles must be
asked for a little more over time. Each week Franco tries to do a few more reps or to lift a
bit more weight. He follows one simple rule: if he does 2 reps more than the target on his
last set, he moves to a heavier weight in the next session.

Following this by hand is slow. Every set has to be compared with the week before, and it is
easy to miss an exercise that has stopped improving. Gym Tracker does this work for him.

At the gym, Franco writes each set in a Google Sheet on his phone. The sheet is published as
an Excel file behind a private link.

In Azure, a small program called the worker downloads this file every 15 minutes. It reads
every set and works out:

- the personal record for each exercise
- the exercises that have not improved for 3 weeks
- how much work each muscle group did during the week
- what to lift in the next session, for example "go up to 10 kg"

The worker saves its results in Azure Storage. A website, the web app, reads them and shows
a dashboard. Before training, Franco opens the dashboard and sees the target of each exercise
with a short piece of advice. If he does not want to wait for the next run, he presses
"Sync now" and the worker runs right away.

### What we set out to deliver

The goal of the project is not the app itself. The goal is to run it on Azure the way a real
company would.

The web app runs on Azure App Service. The worker runs as an Azure Container Apps job. Both
are built from the same Docker image. A Docker image is a package that holds the code and
everything the code needs to run. GitHub Actions builds this image and stores it in Azure
Container Registry.

The web app and the worker are connected to a private network (a VNet). Storage and Key Vault
refuse every request that does not come from this network, even one with a valid identity.
The only public entry is the website address, which uses HTTPS.

The link to the sheet is a secret, so it is kept in Azure Key Vault and never in the code.
Each app has its own managed identity. Azure uses this identity to let the app read storage
and secrets without any password.

Every resource is created by Terraform code. Nothing is set up by hand in the Azure portal,
except the storage account that holds the Terraform state. Azure Monitor watches the system
and sends an email alert when something goes wrong, for example when the website stops
answering.
