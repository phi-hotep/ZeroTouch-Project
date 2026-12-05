// Monthly cost budget scoped to this resource group, with alerts at 50% and 100% of
// actual spend. Amount is in the subscription's billing currency.
//
// Notifications go to the resource group's Owners by default (contactRoles), so no
// email address has to live in a parameter file. Add contactEmails to notify others.

param budgetName string
param amount int

@description('First day of a month, yyyy-MM-dd. Pin it in the .bicepparam so re-deploys in later months do not try to move the start date.')
param startDate string

param contactEmails array = []
param contactRoles array = [ 'Owner' ]

resource budget 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: budgetName
  properties: {
    category: 'Cost'
    amount: amount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: startDate
    }
    notifications: {
      actual50: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 50
        thresholdType: 'Actual'
        contactEmails: contactEmails
        contactRoles: contactRoles
      }
      actual100: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: contactEmails
        contactRoles: contactRoles
      }
    }
  }
}
