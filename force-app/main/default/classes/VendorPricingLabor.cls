/** ALLDATA's on-demand VIN, component and Parts & Labor resources. */
public with sharing class VendorPricingLabor {
    private static final String VENDOR = 'ALLDATA';
    private static final Pattern ID_PATTERN = Pattern.compile('[0-9]+');
    private static final Pattern UPATH_PATTERN = Pattern.compile('[0-9]+(?:,[0-9]+)*');
    private static final Pattern PARAMETER = Pattern.compile('[a-zA-Z][a-zA-Z0-9]*');

    public class Vehicle {
        public String id;
        public String label;
    }

    public class Component {
        public String key;
        public String label;
        public String componentId;
        public String typeId;
        public String upath;
    }

    public class LaborChoice {
        public String key;
        public String operation;
        public String qualifier;
        public Decimal standardTime;
        public Decimal warrantyTime;
        public String skill;
    }

    public class Result {
        public List<Vehicle> vehicles = new List<Vehicle>();
        public List<Component> components = new List<Component>();
        public List<LaborChoice> choices = new List<LaborChoice>();
        public String selectedCarId;
        public Id repairShopId;
        public String repairShopName;
    }

    private class Resource {
        public VendorPricingMetadataRepository.CalloutConfiguration config;
        public List<Vendor_Field_Mapping__mdt> outbound = new List<Vendor_Field_Mapping__mdt>();
        public Map<String, Vendor_Field_Mapping__mdt> inbound = new Map<String, Vendor_Field_Mapping__mdt>();

        public Resource(String operation) {
            config = VendorPricingRuntime.endpoint(VENDOR, operation, 'ON_DEMAND');
            if (config.endpoint.HTTP_Method__c != 'GET' || config.endpoint.Requires_Authentication__c != true ||
                config.endpoint.Prerequisite_Endpoint_Code__c != null ||
                VendorPricingAuthenticationService.appliesTo(config)) {
                throw new VendorPricingRuntime.PricingException('Configure Native Named Credential OAuth for ALLDATA GET.');
            }
            Id endpointId = config.endpoint.Id;
            for (Vendor_Field_Mapping__mdt mapping : [
                SELECT Direction__c, Transport_Location__c, Internal_Field_Code__c, Collection_Path__c,
                       Vendor_Field_Path__c, Requirement_Mode__c
                FROM Vendor_Field_Mapping__mdt
                WHERE Vendor_Endpoint__c = :endpointId AND Active__c = true
                ORDER BY Sequence__c, DeveloperName
            ]) {
                if (mapping.Direction__c == 'OUTBOUND') outbound.add(mapping);
                if (mapping.Direction__c == 'INBOUND') inbound.put(mapping.Internal_Field_Code__c, mapping);
            }
        }

        public Vendor_Field_Mapping__mdt field(String code) {
            if (!inbound.containsKey(code)) {
                throw new VendorPricingRuntime.PricingException('Configure the ALLDATA mapping for ' + code + '.');
            }
            return inbound.get(code);
        }

        public Object read(Object row, String code) {
            return VendorPricingRuntime.at(row, field(code).Vendor_Field_Path__c);
        }

        public List<Object> collection(Object root, String code) {
            return VendorPricingRuntime.asList(VendorPricingRuntime.at(root, field(code).Collection_Path__c));
        }

        public Map<String, Object> get(Map<String, String> values, List<String> query, String stage) {
            String path = buildPath(config.endpoint.Relative_Path__c, outbound, values, query);
            config.endpoint = config.endpoint.clone(true, false, false, false);
            config.endpoint.Relative_Path__c = path;
            VendorPricingHttpTransport.Response response = VendorPricingRuntime.send(config, null);
            VendorPricingRuntime.log(VENDOR, stage, response.code, response.statusCode);
            return VendorPricingRuntime.requireJson(response, stage);
        }
    }

    public static Result search(VendorPricingRequestContext context, String requestedCarId, String componentKey) {
        Result result = new Result();
        result.repairShopId = context.repairShopAccountId;
        result.repairShopName = context.repairShopName;
        Resource vinResource = new Resource('VIN_LOOKUP');
        Map<String, Object> vin = vinResource.get(
            new Map<String, String>{'VIN' => context.vin.trim().toUpperCase()},
            new List<String>{'locale=en_US','scope=summary'}, 'VIN_LOOKUP'
        );
        requireArray(vin, vinResource.field('ALLDATA_CAR_ID').Collection_Path__c, 'ALLDATA VIN');
        Set<String> vehicleIds = new Set<String>();
        for (Object candidate : vinResource.collection(vin, 'ALLDATA_CAR_ID')) {
            String id = VendorPricingRuntime.toText(vinResource.read(candidate, 'ALLDATA_CAR_ID'));
            if (!numericId(id) || !vehicleIds.add(id)) continue;
            Vehicle vehicle = new Vehicle();
            vehicle.id = id;
            vehicle.label = VendorPricingRuntime.toText(vinResource.read(candidate, 'ALLDATA_VEHICLE_DESCRIPTION'));
            if (vehicle.label == null) vehicle.label = 'Vehicle ' + id;
            result.vehicles.add(vehicle);
        }
        if (String.isNotBlank(requestedCarId) && !vehicleIds.contains(requestedCarId)) {
            throw new VendorPricingRuntime.PricingException('Select a vehicle returned for this VIN.');
        }
        result.selectedCarId = requestedCarId;
        if (result.selectedCarId == null && result.vehicles.size() == 1) {
            result.selectedCarId = result.vehicles[0].id;
        }
        if (result.selectedCarId == null) return result;

        Resource treeResource = new Resource('COMPONENT_TREE');
        Map<String, Object> tree = treeResource.get(
            new Map<String, String>{'ALLDATA_CAR_ID' => result.selectedCarId},
            new List<String>{'flatten=true'}, 'COMPONENT_TREE'
        );
        verifyCar(tree, '_embedded.car.id', result.selectedCarId);
        result.components = components(treeResource, tree);
        if (String.isBlank(componentKey)) return result;

        Component selected;
        for (Component option : result.components) {
            if (option.key == componentKey) {
                selected = option;
                break;
            }
        }
        if (selected == null) {
            throw new VendorPricingRuntime.PricingException('Select an available Parts and Labor component.');
        }
        Resource laborResource = new Resource('PARTS_LABOR');
        Map<String, Object> article = laborResource.get(
            new Map<String, String>{
                'ALLDATA_CAR_ID' => result.selectedCarId, 'ALLDATA_COMPONENT_ID' => selected.componentId,
                'ALLDATA_INFORMATION_TYPE_ID' => selected.typeId, 'ALLDATA_UPATH' => selected.upath
            },
            new List<String>{'locale=en_US'}, 'PARTS_LABOR'
        );
        verifyCar(article, 'car.id', result.selectedCarId);
        if (VendorPricingRuntime.toText(article.get('id')) != selected.typeId) {
            throw new VendorPricingRuntime.PricingException('ALLDATA returned a different information type.');
        }
        result.choices = parseLabor(
            laborResource.collection(article, 'ALLDATA_LABOR_OPERATION'),
            laborResource.field('ALLDATA_LABOR_OPERATION').Vendor_Field_Path__c,
            laborResource.field('ALLDATA_LABOR_QUALIFIER_NAME').Vendor_Field_Path__c,
            laborResource.field('ALLDATA_STANDARD_TIME').Vendor_Field_Path__c
        );
        return result;
    }

    private static List<Component> components(Resource treeResource, Map<String, Object> tree) {
        List<Component> choices = new List<Component>();
        String rootPath = treeResource.field('ALLDATA_COMPONENT_ID').Collection_Path__c;
        String types = treeResource.field('ALLDATA_INFORMATION_TYPE_ID').Collection_Path__c;
        requireArray(tree, rootPath, 'ALLDATA component tree');
        if (String.isBlank(types) || !types.startsWith(rootPath + '.')) {
            throw new VendorPricingRuntime.PricingException('Check the ALLDATA information type collection mapping.');
        }
        String typePath = types.substring(rootPath.length() + 1);
        for (Object item : treeResource.collection(tree, 'ALLDATA_COMPONENT_ID')) {
            String id = VendorPricingRuntime.toText(treeResource.read(item, 'ALLDATA_COMPONENT_ID'));
            if (!numericId(id)) continue;
            for (Object info : VendorPricingRuntime.asList(VendorPricingRuntime.at(item, typePath))) {
                String title = VendorPricingRuntime.toText(treeResource.read(info, 'ALLDATA_INFORMATION_TYPE_TITLE'));
                String typeId = VendorPricingRuntime.toText(treeResource.read(info, 'ALLDATA_INFORMATION_TYPE_ID'));
                if (!numericId(typeId) || !new Set<String>{'Parts and Labor','Parts & Labor'}.contains(title)) continue;
                Component option = new Component();
                option.componentId = id;
                option.typeId = typeId;
                option.label = VendorPricingRuntime.toText(treeResource.read(item, 'ALLDATA_COMPONENT_TITLE'));
                if (option.label == null) option.label = 'Component ' + id;
                option.upath = upath(VendorPricingRuntime.toText(treeResource.read(info, 'ALLDATA_INFORMATION_TYPE_LINK')));
                option.key = id + ':' + typeId + ':' + (option.upath == null ? '' : option.upath);
                choices.add(option);
            }
        }
        return choices;
    }

    @TestVisible
    private static List<LaborChoice> parseLabor(List<Object> operations, String operationPath, String namePath, String timePath) {
        List<LaborChoice> result = new List<LaborChoice>();
        for (Object operation : operations) {
            String label = VendorPricingRuntime.toText(VendorPricingRuntime.at(operation, operationPath));
            if (label != null) flatten(operation, label, '', namePath, timePath, result);
        }
        return result;
    }

    private static void flatten(
        Object node, String operation, String path, String namePath, String timePath, List<LaborChoice> result
    ) {
        String label = VendorPricingRuntime.toText(VendorPricingRuntime.at(node, namePath));
        String fullPath = label == null ? path : (path == '' ? label : path + ' > ' + label);
        Object labor = VendorPricingRuntime.at(node, 'labor');
        Decimal standardTime = VendorPricingRuntime.toNumber(VendorPricingRuntime.at(node, timePath));
        if (labor instanceof Map<String, Object>) {
            LaborChoice row = new LaborChoice();
            row.key = String.valueOf(result.size());
            row.operation = operation;
            row.qualifier = fullPath;
            row.standardTime = standardTime != null && standardTime > 0 ? standardTime : null;
            row.warrantyTime = VendorPricingRuntime.toNumber(VendorPricingRuntime.at(labor, 'warrantytime'));
            row.skill = VendorPricingRuntime.toText(VendorPricingRuntime.at(labor, 'skill'));
            result.add(row);
        }
        for (Object child : VendorPricingRuntime.asList(VendorPricingRuntime.at(node, 'qualifiers'))) {
            flatten(child, operation, fullPath, namePath, timePath, result);
        }
    }

    @TestVisible
    private static String buildPath(
        String template, List<Vendor_Field_Mapping__mdt> mappings, Map<String, String> values, List<String> fixedQuery
    ) {
        String path = template;
        List<String> query = fixedQuery.clone();
        if (String.isBlank(path) || path.contains('?') || !path.startsWith('/ADAG/')) {
            throw new VendorPricingRuntime.PricingException('Use an ALLDATA relative path template.');
        }
        for (Vendor_Field_Mapping__mdt mapping : mappings) {
            String key = mapping.Vendor_Field_Path__c;
            String value = values.get(mapping.Internal_Field_Code__c);
            if (key == null || !PARAMETER.matcher(key).matches() ||
                (String.isBlank(value) && mapping.Requirement_Mode__c == 'REQUIRED')) {
                throw new VendorPricingRuntime.PricingException('Check the ALLDATA request parameter mapping.');
            }
            if (String.isBlank(value)) continue;
            String encoded = EncodingUtil.urlEncode(value, 'UTF-8');
            if (mapping.Transport_Location__c == 'PATH_PARAMETER') {
                path = path.replace('{' + key + '}', encoded);
            } else if (mapping.Transport_Location__c == 'QUERY_STRING') {
                query.add(key + '=' + encoded);
            }
        }
        if (path.contains('{') || path.contains('}')) {
            throw new VendorPricingRuntime.PricingException('An ALLDATA endpoint template parameter is missing.');
        }
        return query.isEmpty() ? path : path + '?' + String.join(query, '&');
    }

    private static Boolean numericId(String value) {
        return value != null && ID_PATTERN.matcher(value).matches();
    }

    private static void verifyCar(Map<String, Object> body, String path, String expected) {
        if (VendorPricingRuntime.toText(VendorPricingRuntime.at(body, path)) != expected) {
            throw new VendorPricingRuntime.PricingException('ALLDATA returned data for a different vehicle.');
        }
    }

    private static void requireArray(Map<String, Object> body, String path, String stage) {
        if (!(VendorPricingRuntime.at(body, path) instanceof List<Object>)) {
            throw new VendorPricingRuntime.PricingException(stage + ' returned an unexpected response.');
        }
    }

    private static String upath(String link) {
        if (link == null || !link.contains('?')) return null;
        for (String pair : link.substringAfter('?').split('&')) {
            if (!pair.startsWith('upath=')) continue;
            String value = EncodingUtil.urlDecode(pair.substringAfter('='), 'UTF-8');
            if (!UPATH_PATTERN.matcher(value).matches()) {
                throw new VendorPricingRuntime.PricingException('ALLDATA returned an invalid component ancestry.');
            }
            return value;
        }
        return null;
    }
}