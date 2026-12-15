# Networking Layer (`infra/terraform/networking`)

Provisions the foundational network topology for **TenetRAG** across multiple Availability Zones so downstream layers (`database`, `ingestion`, and retrieval/generation) can attach cleanly via `terraform_remote_state` without duplicating network logic or creating security-group cycles.

## Topology & Design Decisions

* **Three Subnet Tiers:**
  * **Public subnets:** Route `0.0.0.0/0` to the Internet Gateway (`igw`) for public ingress endpoints (e.g., ALB) and NAT gateways.
  * **Private subnets:** Route `0.0.0.0/0` through NAT Gateway(s) for outbound access while keeping containers off public IPs.
  * **Database subnets:** Isolated from the Internet Gateway and NAT Gateways for relational/vector database resources.
* **NAT Gateway Cost vs. HA (`single_nat_gateway`):** Defaults to `true` (single NAT Gateway) to keep non-production costs low; set to `false` in production for per-AZ fault isolation.
* **S3 Gateway Endpoint:** Routes S3 traffic from private route tables over AWS internal routing instead of NAT gateways.
* **Standalone Security Group Rules:** Base security groups (`alb`, `workload`, `database`) are created here so downstream layers attach specific ingress/egress rules independently.
* **Default Security Group Lock-Down:** Clears default security group rules to follow least-privilege network hygiene.

## Outputs Consumed by Downstream Layers

* `vpc_id`, `availability_zones`
* `public_subnet_ids`, `private_subnet_ids`, `database_subnet_ids`
* `alb_security_group_id`, `workload_security_group_id`, `database_security_group_id`