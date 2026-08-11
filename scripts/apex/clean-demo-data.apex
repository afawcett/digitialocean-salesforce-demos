List<Customer_Feedback__c> feedback = [
  SELECT Id FROM Customer_Feedback__c WHERE External_Id__c LIKE 'fb-%'
];
delete feedback;

List<Product2> products = [
  SELECT Id FROM Product2 WHERE External_Id__c LIKE 'prod-%'
];
delete products;

System.debug('Deleted feedback=' + feedback.size() + ' products=' + products.size());
